require "compiler/crystal/syntax"
require "./types"
require "../opcode"
require "../register_alloc"

module Citrine
  class BytecodeCompiler
    private def compile_collection_call(
      node : Crystal::Call,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
      dest : UInt8,
      obj_str : String,
    ) : UInt8?
      # Defer to OOP compiler whenever a user-defined class/struct defines this method!
      if node.obj && !node.obj.is_a?(Crystal::Path) && !node.obj.is_a?(Crystal::Generic) && user_type_defines_method?(node.obj, node.name)
        return nil
      end

      recv_type = infer_expr_type(node.obj)
      clean_obj_str = receiver_type_path_str(node.obj)

      # Defer to OOP compiler whenever receiver is a user module or defines a static/class method!
      if node.obj.is_a?(Crystal::Path) || node.obj.is_a?(Crystal::Generic)
        if @modules.has_key?(clean_obj_str) ||
           @classes[clean_obj_str]?.try(&.class_methods.has_key?(node.name)) == true ||
           @function_indices.has_key?("#{clean_obj_str}.#{node.name}") ||
           @function_indices.has_key?("#{clean_obj_str}::#{node.name}") ||
           (@classes.has_key?(clean_obj_str) && node.name == "new")
          return nil
        end
      end

      # Support Crystal `&proc` block forwarding (`@tracks.each(&block)`, `arr.map(&fn)`, `5.times(&cb)`)
      node = normalize_collection_block_arg(node, recv_type, allocator, instructions, fn)
      if nr_dest = compile_numeric_or_range_iterator(node, allocator, instructions, fn, dest)
        return nr_dest
      end

      # --- 2. Collection Constructors: Hash.new, Array.new, Bytes.new / Slice.new, StaticArray.new ---
      if (clean_obj_str == "Hash" || clean_obj_str.starts_with?("Hash(")) && node.name == "new"
        cap_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(cap_reg, 16_u16)
        instructions << Instruction.new(Instruction.call_native_raw(dest, cap_reg, NativeId::HashNew))
        allocator.free_temp(cap_reg)
        return dest
      end

      if (clean_obj_str == "Array" || clean_obj_str.starts_with?("Array(")) && node.name == "new"
        if node.args.empty?
          cap_reg = allocator.alloc_temp
          instructions << Instruction.encode_load_int(cap_reg, 4_u16)
          instructions << Instruction.new(Instruction.call_native_raw(dest, cap_reg, NativeId::ArrayNew))
          allocator.free_temp(cap_reg)
          return dest
        elsif node.args.size == 1 && node.block.nil?
          cap_reg = compile_node(node.args[0], allocator, instructions, fn)
          instructions << Instruction.new(Instruction.call_native_raw(dest, cap_reg, NativeId::ArrayNew))
          allocator.free_temp(cap_reg)
          return dest
        elsif node.args.size == 2 || (node.args.size == 1 && node.block)
          sz_reg = compile_node(node.args[0], allocator, instructions, fn)
          cap_r = allocator.alloc_temp
          instructions << Instruction.encode_abc(Opcode::Move, cap_r, sz_reg, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, cap_r, NativeId::ArrayNew))
          allocator.free_temp(cap_r)

          fill_reg = node.args.size == 2 ? compile_node(node.args[1], allocator, instructions, fn) : nil
          iter_r = allocator.alloc_temp
          cond_r = allocator.alloc_temp
          one_r = allocator.alloc_temp
          instructions << Instruction.encode_load_int(iter_r, 0_u16)
          instructions << Instruction.encode_load_int(one_r, 1_u16)
          l_start = instructions.size
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, iter_r, sz_reg)
          ex_j = instructions.size
          instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

          v_reg = if blk = node.block
                    bind_block_arg(blk, 0, iter_r, "Int32", allocator, instructions, fn)
                    compile_block_body(blk.body, allocator, instructions, fn)
                  else
                    fill_reg.not_nil!
                  end
          seq_base = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, dest, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, v_reg, 0_u8)
          dummy = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_base, NativeId::ArrayPush))
          allocator.free_temp(dummy)
          allocator.free_temp(seq_base)
          allocator.free_temp((seq_base + 1).to_u8)
          allocator.free_temp(v_reg) if node.block

          instructions << Instruction.encode_abc(Opcode::Add, iter_r, iter_r, one_r)
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_start - instructions.size - 1).to_i16)
          instructions[ex_j] = Instruction.encode_jump_if_false(cond_r, (instructions.size - ex_j - 1).to_i16)

          allocator.free_temp(fill_reg) if fill_reg
          [sz_reg, iter_r, cond_r, one_r].each { |r| allocator.free_temp(r) }
          return dest
        end
      end

      if !clean_obj_str.empty? && (obj_str == "Bytes" || clean_obj_str == "Slice(UInt8)" || clean_obj_str == "Slice" || clean_obj_str.starts_with?("Slice(")) && node.name == "new" && node.args.size >= 1
        arg0_t = infer_expr_type(node.args[0])
        is_ptr_wrap = arg0_t.try(&.starts_with?("Pointer")) == true && node.args.size == 2
        slice_t = obj_str == "Bytes" ? "Slice(UInt8)" : (clean_obj_str == "Slice" ? (node.args.size >= 2 ? "Slice(#{infer_expr_type(node.args[1]) || "Int32"})" : "Slice(UInt8)") : clean_obj_str)
        stride = pointer_element_stride(slice_t)
        is_atomic = pointer_is_atomic?(slice_t)

        sl_ptr_reg : UInt8
        sl_sz_reg : UInt8
        if is_ptr_wrap
          sl_ptr_reg = compile_node(node.args[0], allocator, instructions, fn)
          sl_sz_reg = compile_node(node.args[1], allocator, instructions, fn)
        else
          sl_sz_reg = compile_node(node.args[0], allocator, instructions, fn)
          sl_ptr_reg = allocator.alloc_temp
          bytes_reg = if stride == 1
                        br = allocator.alloc_temp
                        instructions << Instruction.encode_abc(Opcode::Move, br, sl_sz_reg, 0_u8)
                        br
                      else
                        br = allocator.alloc_temp
                        st_r = allocator.alloc_temp
                        instructions << Instruction.encode_load_int(st_r, stride.to_u16)
                        instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, br, sl_sz_reg, st_r)
                        allocator.free_temp(st_r)
                        br
                      end
          mal_op = is_atomic ? NativeId::PointerMallocAtomic : NativeId::PointerMallocBytes
          instructions << Instruction.new(Instruction.call_native_raw(sl_ptr_reg, bytes_reg, mal_op))
          allocator.free_temp(bytes_reg)

          if node.args.size >= 2 || node.block
            set_op = case stride
                     when 1 then NativeId::PointerSetU8
                     when 2 then NativeId::PointerSetU16
                     else        NativeId::PointerSet
                     end
            fill_r = node.args.size >= 2 ? compile_node(node.args[1], allocator, instructions, fn) : nil
            iter_r = allocator.alloc_temp
            cond_r = allocator.alloc_temp
            one_r = allocator.alloc_temp
            instructions << Instruction.encode_load_int(iter_r, 0_u16)
            instructions << Instruction.encode_load_int(one_r, 1_u16)
            l_start = instructions.size
            instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, iter_r, sl_sz_reg)
            ex_j = instructions.size
            instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

            v_r = if blk = node.block
                    bind_block_arg(blk, 0, iter_r, "Int32", allocator, instructions, fn)
                    compile_block_body(blk.body, allocator, instructions, fn)
                  else
                    fill_r.not_nil!
                  end
            seq_b = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq_b, sl_ptr_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_b + 1).to_u8, iter_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_b + 2).to_u8, v_r, 0_u8)
            dummy = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_b, set_op))
            allocator.free_temp(dummy)
            3.times { |i| allocator.free_temp((seq_b + i).to_u8) }
            allocator.free_temp(v_r) if node.block

            instructions << Instruction.encode_abc(Opcode::Add, iter_r, iter_r, one_r)
            instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_start - instructions.size - 1).to_i16)
            instructions[ex_j] = Instruction.encode_jump_if_false(cond_r, (instructions.size - ex_j - 1).to_i16)
            allocator.free_temp(fill_r) if fill_r
            [iter_r, cond_r, one_r].each { |r| allocator.free_temp(r) }
          end
        end

        # Allocate 4-field Slice header on Heap: 0=ptr, 1=size, 2=stride, 3=base_alloc_ptr (for sub-slice GC retention)
        seq_new = allocator.alloc_contiguous(3)
        instructions << Instruction.encode_load_int(seq_new, TypeKind::Slice.value)
        instructions << Instruction.encode_load_int((seq_new + 1).to_u8, 4_u16)
        instructions << Instruction.encode_load_int((seq_new + 2).to_u8, 0_u16)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_new, NativeId::ObjectNew))
        3.times { |i| allocator.free_temp((seq_new + i).to_u8) }

        st_val_r = allocator.alloc_temp
        instructions << Instruction.encode_load_int(st_val_r, stride.to_u16)
        base_fields = is_ptr_wrap ? [{0_u16, sl_ptr_reg}, {1_u16, sl_sz_reg}, {2_u16, st_val_r}] : [{0_u16, sl_ptr_reg}, {1_u16, sl_sz_reg}, {2_u16, st_val_r}, {3_u16, sl_ptr_reg}]
        base_fields.each do |(f_idx, f_reg)|
          seq_s = allocator.alloc_contiguous(3)
          instructions << Instruction.encode_abc(Opcode::Move, seq_s, dest, 0_u8)
          instructions << Instruction.encode_load_int((seq_s + 1).to_u8, f_idx)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_s + 2).to_u8, f_reg, 0_u8)
          dummy = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_s, NativeId::ObjectSetField))
          allocator.free_temp(dummy)
          3.times { |i| allocator.free_temp((seq_s + i).to_u8) }
        end
        allocator.free_temp(sl_ptr_reg)
        allocator.free_temp(sl_sz_reg)
        allocator.free_temp(st_val_r)
        return dest
      end

      if is_type_or_module_receiver_node?(node.obj) && obj_str.starts_with?("StaticArray") && node.name == "new"
        sz = 4
        if obj_str =~ /\((\w+),\s*(\d+)\)/
          sz = $2.to_i
        end
        sz_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(sz_reg, sz.to_u16)
        def_val_reg = if node.args.size > 0
                        compile_node(node.args[0], allocator, instructions, fn)
                      else
                        r = allocator.alloc_temp
                        instructions << Instruction.encode_load_nil(r)
                        r
                      end
        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, sz_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, def_val_reg, 0_u8)
        instr_val = Instruction.call_native_raw(dest, seq_base, NativeId::StaticArrayNew)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(sz_reg)
        allocator.free_temp(def_val_reg)
        allocator.free_temp(seq_base)
        allocator.free_temp((seq_base + 1).to_u8)
        return dest
      end

      if is_type_or_module_receiver_node?(node.obj) && (obj_str == "StaticArray" || obj_str.starts_with?("StaticArray(") || obj_str == "::StaticArray") && node.name == "[]"
        cap = node.args.size > 0 ? node.args.size : 4
        cap_reg = emit_int32_const_reg(cap, allocator, instructions)
        instructions << Instruction.new(Instruction.call_native_raw(dest, cap_reg, NativeId::ArrayNew))
        allocator.free_temp(cap_reg)
        node.args.each do |el|
          el_reg = compile_node(el, allocator, instructions, fn)
          seq_p = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_p, dest, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_p + 1).to_u8, el_reg, 0_u8)
          dummy = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_p, NativeId::ArrayPush))
          allocator.free_temp(dummy)
          allocator.free_temp(el_reg)
          allocator.free_temp(seq_p)
          allocator.free_temp((seq_p + 1).to_u8)
        end
        return dest
      end

      # --- 3. String#to_unsafe / Slice#to_unsafe / Array#to_unsafe / Pointer#to_unsafe / Bool#to_unsafe / Enum#to_unsafe ---
      if node.name == "to_unsafe" && node.obj && node.args.empty?
        s_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        if is_string_type?(recv_type) || is_bool_type?(recv_type) || (recv_type && is_enum_type_name?(recv_type)) || recv_type.try(&.starts_with?("Pointer")) == true
          instructions << Instruction.encode_abc(Opcode::Move, dest, s_reg, 0_u8)
          allocator.free_temp(s_reg)
          return dest
        end
        seq_b = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_b, s_reg, 0_u8)
        fld_idx = (recv_type == "Bytes" || recv_type.try(&.starts_with?("Slice")) == true) ? 0_u16 : 2_u16 # 0(slice)=ptr, 8(arr)=data_ptr
        instructions << Instruction.encode_load_int((seq_b + 1).to_u8, fld_idx)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_b, NativeId::ObjectGetField))
        allocator.free_temp(s_reg)
        allocator.free_temp(seq_b)
        allocator.free_temp((seq_b + 1).to_u8)
        return dest
      end

      # --- 3b. Bulk Pointer & Slice Memory Operations: copy_from, copy_to, fill, clear, memcmp ---
      if node.obj && (recv_type.try(&.starts_with?("Pointer")) == true || recv_type == "Bytes" || recv_type.try(&.starts_with?("Slice")) == true)
        is_ptr_recv = recv_type.try(&.starts_with?("Pointer")) == true
        if (node.name == "copy_from" || node.name == "copy_to") && (node.args.size == 1 || node.args.size == 2)
          stride = pointer_element_stride(recv_type)
          self_ptr = compile_sector_buffer_ptr(node.obj.not_nil!, allocator, instructions, fn)
          other_ptr = compile_sector_buffer_ptr(node.args[0], allocator, instructions, fn)
          cnt_r = if node.args.size == 2
                    compile_node(node.args[1], allocator, instructions, fn)
                  else
                    # 1-arg Slice#copy_to(slice_or_ptr) / Slice#copy_from(slice): use receiver Slice size
                    sl_obj = compile_node(node.obj.not_nil!, allocator, instructions, fn)
                    sz_f = emit_int32_const_reg(1, allocator, instructions)
                    sr = emit_native_call(NativeId::ObjectGetField, [sl_obj, sz_f], allocator, instructions)
                    allocator.free_temp(sl_obj)
                    allocator.free_temp(sz_f)
                    sr
                  end
          bytes_r = if stride == 1
                      cnt_r
                    else
                      br = allocator.alloc_temp
                      st_r = emit_int32_const_reg(stride, allocator, instructions)
                      instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, br, cnt_r, st_r)
                      allocator.free_temp(st_r)
                      br
                    end
          dst_p = node.name == "copy_to" ? other_ptr : self_ptr
          src_p = node.name == "copy_to" ? self_ptr : other_ptr
          emit_c_abi_dispatch(CAbiDispatchOp::C_MEM_COPY, [dst_p, src_p, bytes_r], allocator, instructions, dest)
          allocator.free_temp(bytes_r) if bytes_r != cnt_r
          [self_ptr, other_ptr, cnt_r].each { |r| allocator.free_temp(r) }
          return dest
        elsif node.name == "memcmp" && is_ptr_recv && node.args.size == 2
          stride = pointer_element_stride(recv_type)
          pa_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          pb_r = compile_sector_buffer_ptr(node.args[0], allocator, instructions, fn)
          cnt_r = compile_node(node.args[1], allocator, instructions, fn)
          bytes_r = if stride == 1
                      cnt_r
                    else
                      br = allocator.alloc_temp
                      st_r = emit_int32_const_reg(stride, allocator, instructions)
                      instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, br, cnt_r, st_r)
                      allocator.free_temp(st_r)
                      br
                    end
          emit_c_abi_dispatch(CAbiDispatchOp::C_MEM_CMP, [pa_r, pb_r, bytes_r], allocator, instructions, dest)
          allocator.free_temp(bytes_r) if bytes_r != cnt_r
          [pa_r, pb_r, cnt_r].each { |r| allocator.free_temp(r) }
          return dest
        elsif node.name == "clear" && is_ptr_recv && node.args.size <= 1
          stride = pointer_element_stride(recv_type)
          ptr_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          cnt_r = node.args.size == 1 ? compile_node(node.args[0], allocator, instructions, fn) : emit_int32_const_reg(1, allocator, instructions)
          bytes_r = if stride == 1
                      cnt_r
                    else
                      br = allocator.alloc_temp
                      st_r = emit_int32_const_reg(stride, allocator, instructions)
                      instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, br, cnt_r, st_r)
                      allocator.free_temp(st_r)
                      br
                    end
          z_r = emit_int32_const_reg(0, allocator, instructions)
          emit_c_abi_dispatch(CAbiDispatchOp::C_MEM_SET, [ptr_r, z_r, bytes_r], allocator, instructions, dest)
          allocator.free_temp(bytes_r) if bytes_r != cnt_r
          [ptr_r, cnt_r, z_r].each { |r| allocator.free_temp(r) }
          return dest
        elsif node.name == "fill" && is_ptr_recv && node.args.size == 2
          stride = pointer_element_stride(recv_type)
          ptr_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          cnt_r = compile_node(node.args[0], allocator, instructions, fn)
          val_r = compile_node(node.args[1], allocator, instructions, fn)
          if stride == 1
            emit_c_abi_dispatch(CAbiDispatchOp::C_MEM_SET, [ptr_r, val_r, cnt_r], allocator, instructions, dest)
          else
            set_op = stride == 2 ? NativeId::PointerSetU16 : NativeId::PointerSet
            iter_r = emit_int32_const_reg(0, allocator, instructions)
            one_r = emit_int32_const_reg(1, allocator, instructions)
            cond_r = allocator.alloc_temp
            l_top = instructions.size
            instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, iter_r, cnt_r)
            j_done = instructions.size
            instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)
            dummy = emit_native_call(set_op, [ptr_r, iter_r, val_r], allocator, instructions)
            allocator.free_temp(dummy)
            instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, iter_r, iter_r, one_r)
            instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_top - instructions.size - 1).to_i16)
            instructions[j_done] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_done - 1).to_i16)
            instructions << Instruction.encode_abc(Opcode::Move, dest, ptr_r, 0_u8)
            [iter_r, one_r, cond_r].each { |r| allocator.free_temp(r) }
          end
          [ptr_r, cnt_r, val_r].each { |r| allocator.free_temp(r) }
          return dest
        end
      end

      # --- 4. Indexing: [], []?, []= across String, Pointer, Slice, Hash, NamedTuple, Array ---
      if (node.name == "[]" || node.name == "[]?") && node.obj && (node.args.size == 1 || node.args.size == 2)
        bracket_recv_type = recv_type || (node.obj.is_a?(Crystal::Path) ? node.obj.as(Crystal::Path).names.last : nil)

        # String slicing & indexing: str[start, count], str[range], str[idx]
        if is_string_type?(bracket_recv_type)
          str_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          if node.args.size == 2
            st_reg = compile_node(node.args[0], allocator, instructions, fn)
            cnt_reg = compile_node(node.args[1], allocator, instructions, fn)
            seq_base = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq_base, str_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, st_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 2).to_u8, cnt_reg, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::StringSlice))
            allocator.free_temp(str_reg)
            allocator.free_temp(st_reg)
            allocator.free_temp(cnt_reg)
            3.times { |i| allocator.free_temp((seq_base + i).to_u8) }
            return dest
          elsif is_range_expr?(node.args[0])
            from_r, to_r, excl_r, static_excl = compile_range_bounds(node.args[0], allocator, instructions, fn)
            len_r = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(len_r, str_reg, NativeId::StringSize))
            zero_r = allocator.alloc_temp
            cmp_r = allocator.alloc_temp
            instructions << Instruction.encode_load_int(zero_r, 0_u16)

            # Normalize negative `from` and `to`
            instructions << Instruction.encode_cmp(CompareSubOp::Lt, cmp_r, from_r, zero_r)
            j_fpos = instructions.size
            instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
            instructions << Instruction.encode_abc(Opcode::Add, from_r, from_r, len_r)
            instructions[j_fpos] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - j_fpos - 1).to_i16)

            instructions << Instruction.encode_cmp(CompareSubOp::Lt, cmp_r, to_r, zero_r)
            j_tpos = instructions.size
            instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
            instructions << Instruction.encode_abc(Opcode::Add, to_r, to_r, len_r)
            instructions[j_tpos] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - j_tpos - 1).to_i16)

            cnt_r = allocator.alloc_temp
            instructions << Instruction.encode_abc(Opcode::Sub, cnt_r, to_r, from_r)
            if excl_r
              j_ex = instructions.size
              instructions << Instruction.encode_jump_if_true(excl_r, 0_i16)
              one_r = allocator.alloc_temp
              instructions << Instruction.encode_load_int(one_r, 1_u16)
              instructions << Instruction.encode_abc(Opcode::Add, cnt_r, cnt_r, one_r)
              allocator.free_temp(one_r)
              instructions[j_ex] = Instruction.encode_jump_if_true(excl_r, (instructions.size - j_ex - 1).to_i16)
              allocator.free_temp(excl_r)
            elsif !static_excl
              one_r = allocator.alloc_temp
              instructions << Instruction.encode_load_int(one_r, 1_u16)
              instructions << Instruction.encode_abc(Opcode::Add, cnt_r, cnt_r, one_r)
              allocator.free_temp(one_r)
            end

            seq_base = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq_base, str_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, from_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 2).to_u8, cnt_r, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::StringSlice))
            [str_reg, from_r, to_r, len_r, zero_r, cmp_r, cnt_r].each { |r| allocator.free_temp(r) }
            3.times { |i| allocator.free_temp((seq_base + i).to_u8) }
            return dest
          else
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
        end

        # Zero-copy Slice 2-arg sub-slice: slice[start, count] (preserves base_alloc_ptr in field 3!)
        if node.args.size == 2 && bracket_recv_type.try(&.starts_with?("Slice")) == true
          s_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          st_reg = compile_node(node.args[0], allocator, instructions, fn)
          cnt_reg = compile_node(node.args[1], allocator, instructions, fn)
          old_ptr = allocator.alloc_temp
          stride_r = allocator.alloc_temp
          base_r = allocator.alloc_temp

          [{0_u16, old_ptr}, {2_u16, stride_r}, {3_u16, base_r}].each do |(f_idx, out_r)|
            seq_g = allocator.alloc_contiguous(2)
            instructions << Instruction.encode_abc(Opcode::Move, seq_g, s_reg, 0_u8)
            instructions << Instruction.encode_load_int((seq_g + 1).to_u8, f_idx)
            instructions << Instruction.new(Instruction.call_native_raw(out_r, seq_g, NativeId::ObjectGetField))
            allocator.free_temp(seq_g)
            allocator.free_temp((seq_g + 1).to_u8)
          end

          byte_off = allocator.alloc_temp
          new_ptr = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, byte_off, st_reg, stride_r)
          instructions << Instruction.encode_abc(Opcode::Add, new_ptr, old_ptr, byte_off)
          allocator.free_temp(byte_off)

          seq_new = allocator.alloc_contiguous(3)
          instructions << Instruction.encode_load_int(seq_new, TypeKind::Slice.value)
          instructions << Instruction.encode_load_int((seq_new + 1).to_u8, 4_u16)
          instructions << Instruction.encode_load_int((seq_new + 2).to_u8, 0_u16)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq_new, NativeId::ObjectNew))
          3.times { |i| allocator.free_temp((seq_new + i).to_u8) }

          [{0_u16, new_ptr}, {1_u16, cnt_reg}, {2_u16, stride_r}, {3_u16, base_r}].each do |(f_idx, f_reg)|
            seq_s = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq_s, dest, 0_u8)
            instructions << Instruction.encode_load_int((seq_s + 1).to_u8, f_idx)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_s + 2).to_u8, f_reg, 0_u8)
            dummy = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_s, NativeId::ObjectSetField))
            allocator.free_temp(dummy)
            3.times { |i| allocator.free_temp((seq_s + i).to_u8) }
          end

          [s_reg, st_reg, cnt_reg, old_ptr, stride_r, base_r, new_ptr].each { |r| allocator.free_temp(r) }
          return dest
        end

        # Array 2-arg slice: arr[start, count]
        if node.args.size == 2
          arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          st_reg = compile_node(node.args[0], allocator, instructions, fn)
          cnt_reg = compile_node(node.args[1], allocator, instructions, fn)
          sz_r = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
          cap_r = allocator.alloc_temp
          instructions << Instruction.encode_abc(Opcode::Move, cap_r, cnt_reg, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, cap_r, NativeId::ArrayNew))
          allocator.free_temp(cap_r)

          i_r = allocator.alloc_temp
          one_r = allocator.alloc_temp
          cond_r = allocator.alloc_temp
          cur_idx = allocator.alloc_temp
          instructions << Instruction.encode_load_int(i_r, 0_u16)
          instructions << Instruction.encode_load_int(one_r, 1_u16)
          l_st = instructions.size
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, cnt_reg)
          j_ex1 = instructions.size
          instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)
          instructions << Instruction.encode_abc(Opcode::Add, cur_idx, st_reg, i_r)
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, cur_idx, sz_r)
          j_ex2 = instructions.size
          instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

          el_r = allocator.alloc_temp
          seq_g = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_g, arr_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, cur_idx, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(el_r, seq_g, NativeId::ArrayGet))
          instructions << Instruction.encode_abc(Opcode::Move, seq_g, dest, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, el_r, 0_u8)
          dummy = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_g, NativeId::ArrayPush))
          allocator.free_temp(dummy)
          allocator.free_temp(el_r)
          allocator.free_temp(seq_g)
          allocator.free_temp((seq_g + 1).to_u8)

          instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
          end_s = instructions.size
          instructions[j_ex1] = Instruction.encode_jump_if_false(cond_r, (end_s - j_ex1 - 1).to_i16)
          instructions[j_ex2] = Instruction.encode_jump_if_false(cond_r, (end_s - j_ex2 - 1).to_i16)
          [arr_reg, st_reg, cnt_reg, sz_r, i_r, one_r, cond_r, cur_idx].each { |r| allocator.free_temp(r) }
          return dest
        end

        if bracket_recv_type
          clean_vtype = bracket_recv_type.split("(").first.strip
          clean_vtype = clean_vtype[2..-1] if clean_vtype.starts_with?("::")

          if clean_vtype.starts_with?("Pointer")
            raw_ptr_elem = raw_container_elem_type(bracket_recv_type)
            if raw_ptr_elem && raw_ptr_elem.starts_with?("StaticArray(") && raw_ptr_elem.ends_with?(")")
              row_stride = pointer_element_stride(bracket_recv_type)
              ptr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
              idx_reg = compile_node(node.args[0], allocator, instructions, fn)
              if row_stride == 1
                instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, dest, ptr_reg, idx_reg)
              else
                st_r = emit_int32_const_reg(row_stride, allocator, instructions)
                off_r = allocator.alloc_temp
                instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, off_r, idx_reg, st_r)
                instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, dest, ptr_reg, off_r)
                allocator.free_temp(st_r)
                allocator.free_temp(off_r)
              end
              allocator.free_temp(ptr_reg)
              allocator.free_temp(idx_reg)
              return dest
            end
            if c_rec = resolve_c_record(raw_ptr_elem)
              ptr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
              idx_reg = compile_node(node.args[0], allocator, instructions, fn)
              addr_r = allocator.alloc_temp
              if c_rec.byte_size == 1
                instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, addr_r, ptr_reg, idx_reg)
              else
                st_r = emit_int32_const_reg(c_rec.byte_size, allocator, instructions)
                off_r = allocator.alloc_temp
                instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, off_r, idx_reg, st_r)
                instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, addr_r, ptr_reg, off_r)
                allocator.free_temp(st_r)
                allocator.free_temp(off_r)
              end
              emit_c_record_copy(c_rec, addr_r, allocator, instructions, dest)
              [ptr_reg, idx_reg, addr_r].each { |r| allocator.free_temp(r) }
              return dest
            end
            get_op = pointer_get_op(bracket_recv_type)
            ptr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
            idx_reg = compile_node(node.args[0], allocator, instructions, fn)
            seq_base = allocator.alloc_contiguous(2)
            instructions << Instruction.encode_abc(Opcode::Move, seq_base, ptr_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, idx_reg, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, get_op))
            allocator.free_temp(ptr_reg)
            allocator.free_temp(idx_reg)
            allocator.free_temp(seq_base)
            allocator.free_temp((seq_base + 1).to_u8)
            return dest
          end

          if clean_vtype == "Bytes" || clean_vtype.starts_with?("Slice")
            get_op = pointer_get_op(bracket_recv_type)
            s_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
            idx_reg = compile_node(node.args[0], allocator, instructions, fn)
            if node.name == "[]?" && unwrap_element_type(bracket_recv_type) == "Int32"
              sz_r = allocator.alloc_temp
              zero_r = allocator.alloc_temp
              ge_r = allocator.alloc_temp
              lt_r = allocator.alloc_temp
              ok_r = allocator.alloc_temp
              seq_sz = allocator.alloc_contiguous(2)
              instructions << Instruction.encode_abc(Opcode::Move, seq_sz, s_reg, 0_u8)
              instructions << Instruction.encode_load_int((seq_sz + 1).to_u8, 1_u16)
              instructions << Instruction.new(Instruction.call_native_raw(sz_r, seq_sz, NativeId::ObjectGetField))
              allocator.free_temp(seq_sz)
              allocator.free_temp((seq_sz + 1).to_u8)
              instructions << Instruction.encode_load_int(zero_r, 0_u16)
              instructions << Instruction.encode_cmp(CompareSubOp::Ge, ge_r, idx_reg, zero_r)
              instructions << Instruction.encode_cmp(CompareSubOp::Lt, lt_r, idx_reg, sz_r)
              instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, ok_r, ge_r, lt_r)
              instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, dest, 0x8000_u16)
              j_oob = instructions.size
              instructions << Instruction.encode_jump_if_false(ok_r, 0_i16)
              ptr_r = allocator.alloc_temp
              seq_b = allocator.alloc_contiguous(2)
              instructions << Instruction.encode_abc(Opcode::Move, seq_b, s_reg, 0_u8)
              instructions << Instruction.encode_load_int((seq_b + 1).to_u8, 0_u16)
              instructions << Instruction.new(Instruction.call_native_raw(ptr_r, seq_b, NativeId::ObjectGetField))
              instructions << Instruction.encode_abc(Opcode::Move, seq_b, ptr_r, 0_u8)
              instructions << Instruction.encode_abc(Opcode::Move, (seq_b + 1).to_u8, idx_reg, 0_u8)
              instructions << Instruction.new(Instruction.call_native_raw(dest, seq_b, get_op))
              instructions[j_oob] = Instruction.encode_jump_if_false(ok_r, (instructions.size - j_oob - 1).to_i16)
              [s_reg, idx_reg, sz_r, zero_r, ge_r, lt_r, ok_r, ptr_r, seq_b, (seq_b + 1).to_u8].each { |r| allocator.free_temp(r) }
              return dest
            end
            ptr_r = allocator.alloc_temp
            seq_b = allocator.alloc_contiguous(2)
            instructions << Instruction.encode_abc(Opcode::Move, seq_b, s_reg, 0_u8)
            instructions << Instruction.encode_load_int((seq_b + 1).to_u8, 0_u16)
            instructions << Instruction.new(Instruction.call_native_raw(ptr_r, seq_b, NativeId::ObjectGetField))
            instructions << Instruction.encode_abc(Opcode::Move, seq_b, ptr_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_b + 1).to_u8, idx_reg, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq_b, get_op))
            [s_reg, idx_reg, ptr_r, seq_b, (seq_b + 1).to_u8].each { |r| allocator.free_temp(r) }
            return dest
          end

          if clean_vtype == "Hash" || clean_vtype == "NamedTuple"
            h_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
            k_reg = compile_node(node.args[0], allocator, instructions, fn)
            seq_base = allocator.alloc_contiguous(2)
            instructions << Instruction.encode_abc(Opcode::Move, seq_base, h_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, k_reg, 0_u8)
            if node.name == "[]?" && clean_vtype == "Hash" && unwrap_element_type(bracket_recv_type) == "Int32"
              has_r = allocator.alloc_temp
              instructions << Instruction.new(Instruction.call_native_raw(has_r, seq_base, NativeId::HashHasKey))
              instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, dest, 0x8000_u16)
              j_miss = instructions.size
              instructions << Instruction.encode_jump_if_false(has_r, 0_i16)
              instructions << Instruction.encode_abc(Opcode::Move, seq_base, h_reg, 0_u8)
              instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, k_reg, 0_u8)
              instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::HashGet))
              instructions[j_miss] = Instruction.encode_jump_if_false(has_r, (instructions.size - j_miss - 1).to_i16)
              allocator.free_temp(has_r)
            else
              h_op = node.name == "[]?" ? NativeId::HashGetNil : NativeId::HashGet
              instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, h_op))
            end
            [h_reg, k_reg, seq_base, (seq_base + 1).to_u8].each { |r| allocator.free_temp(r) }
            return dest
          end
        elsif node.args[0].is_a?(Crystal::SymbolLiteral) || node.args[0].is_a?(Crystal::StringLiteral)
          # Untyped receiver indexed by Symbol or String key -> Hash / NamedTuple lookup!
          h_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          k_reg = compile_node(node.args[0], allocator, instructions, fn)
          seq_base = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, h_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, k_reg, 0_u8)
          h_op = node.name == "[]?" ? NativeId::HashGetNil : NativeId::HashGet
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, h_op))
          [h_reg, k_reg, seq_base, (seq_base + 1).to_u8].each { |r| allocator.free_temp(r) }
          return dest
        end

        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        idx_reg = compile_node(node.args[0], allocator, instructions, fn)
        if node.name == "[]?" && bracket_recv_type.try(&.starts_with?("Array")) == true && unwrap_element_type(bracket_recv_type) == "Int32"
          sz_r = allocator.alloc_temp
          zero_r = allocator.alloc_temp
          cmp_neg = allocator.alloc_temp
          ge_r = allocator.alloc_temp
          lt_r = allocator.alloc_temp
          ok_r = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
          instructions << Instruction.encode_load_int(zero_r, 0_u16)
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cmp_neg, idx_reg, zero_r)
          j_nonneg = instructions.size
          instructions << Instruction.encode_jump_if_false(cmp_neg, 0_i16)
          instructions << Instruction.encode_abc(Opcode::Add, idx_reg, idx_reg, sz_r)
          instructions[j_nonneg] = Instruction.encode_jump_if_false(cmp_neg, (instructions.size - j_nonneg - 1).to_i16)
          instructions << Instruction.encode_cmp(CompareSubOp::Ge, ge_r, idx_reg, zero_r)
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, lt_r, idx_reg, sz_r)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, ok_r, ge_r, lt_r)
          instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, dest, 0x8000_u16)
          j_oob = instructions.size
          instructions << Instruction.encode_jump_if_false(ok_r, 0_i16)
          seq_base = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, arr_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, idx_reg, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::ArrayGet))
          instructions[j_oob] = Instruction.encode_jump_if_false(ok_r, (instructions.size - j_oob - 1).to_i16)
          [arr_reg, idx_reg, sz_r, zero_r, cmp_neg, ge_r, lt_r, ok_r, seq_base, (seq_base + 1).to_u8].each { |r| allocator.free_temp(r) }
          return dest
        end
        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, idx_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::ArrayGet))
        [arr_reg, idx_reg, seq_base, (seq_base + 1).to_u8].each { |r| allocator.free_temp(r) }
        return dest
      end

      # Index write: arr[idx] = val, ptr[idx] = val, slice[idx] = val, hash[key] = val
      if node.name == "[]=" && node.obj && node.args.size == 2
        bracket_recv_type = recv_type || (node.obj.is_a?(Crystal::Path) ? node.obj.as(Crystal::Path).names.last : nil)

        if bracket_recv_type
          clean_vtype = bracket_recv_type.split("(").first.strip
          clean_vtype = clean_vtype[2..-1] if clean_vtype.starts_with?("::")

          if clean_vtype.starts_with?("Pointer")
            raw_ptr_elem = raw_container_elem_type(bracket_recv_type)
            if raw_ptr_elem && raw_ptr_elem.starts_with?("StaticArray(") && raw_ptr_elem.ends_with?(")")
              row_stride = pointer_element_stride(bracket_recv_type)
              ptr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
              idx_reg = compile_node(node.args[0], allocator, instructions, fn)
              if row_stride == 1
                instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, dest, ptr_reg, idx_reg)
              else
                st_r = emit_int32_const_reg(row_stride, allocator, instructions)
                off_r = allocator.alloc_temp
                instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, off_r, idx_reg, st_r)
                instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, dest, ptr_reg, off_r)
                allocator.free_temp(st_r)
                allocator.free_temp(off_r)
              end
              allocator.free_temp(ptr_reg)
              allocator.free_temp(idx_reg)
              return dest
            end
            if c_rec = resolve_c_record(raw_ptr_elem)
              ptr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
              idx_reg = compile_node(node.args[0], allocator, instructions, fn)
              val_reg = compile_node(node.args[1], allocator, instructions, fn)
              addr_r = allocator.alloc_temp
              if c_rec.byte_size == 1
                instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, addr_r, ptr_reg, idx_reg)
              else
                st_r = emit_int32_const_reg(c_rec.byte_size, allocator, instructions)
                off_r = allocator.alloc_temp
                instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, off_r, idx_reg, st_r)
                instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, addr_r, ptr_reg, off_r)
                allocator.free_temp(st_r)
                allocator.free_temp(off_r)
              end
              emit_c_bytes_memcpy(addr_r, val_reg, c_rec.byte_size, allocator, instructions)
              instructions << Instruction.encode_abc(Opcode::Move, dest, val_reg, 0_u8)
              [ptr_reg, idx_reg, val_reg, addr_r].each { |r| allocator.free_temp(r) }
              return dest
            end
            set_op = case pointer_element_stride(bracket_recv_type)
                     when 1 then NativeId::PointerSetU8
                     when 2 then NativeId::PointerSetU16
                     else        NativeId::PointerSet
                     end
            ptr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
            idx_reg = compile_node(node.args[0], allocator, instructions, fn)
            val_reg = compile_node(node.args[1], allocator, instructions, fn)
            seq_base = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq_base, ptr_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, idx_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 2).to_u8, val_reg, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, set_op))
            [ptr_reg, idx_reg, val_reg].each { |r| allocator.free_temp(r) }
            3.times { |i| allocator.free_temp((seq_base + i).to_u8) }
            return dest
          end

          if clean_vtype == "Bytes" || clean_vtype.starts_with?("Slice")
            set_op = case pointer_element_stride(bracket_recv_type)
                     when 1 then NativeId::PointerSetU8
                     when 2 then NativeId::PointerSetU16
                     else        NativeId::PointerSet
                     end
            s_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
            idx_reg = compile_node(node.args[0], allocator, instructions, fn)
            val_reg = compile_node(node.args[1], allocator, instructions, fn)
            ptr_r = allocator.alloc_temp
            seq_g = allocator.alloc_contiguous(2)
            instructions << Instruction.encode_abc(Opcode::Move, seq_g, s_reg, 0_u8)
            instructions << Instruction.encode_load_int((seq_g + 1).to_u8, 0_u16)
            instructions << Instruction.new(Instruction.call_native_raw(ptr_r, seq_g, NativeId::ObjectGetField))
            allocator.free_temp(seq_g)
            allocator.free_temp((seq_g + 1).to_u8)

            seq_base = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq_base, ptr_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, idx_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 2).to_u8, val_reg, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, set_op))
            [s_reg, idx_reg, val_reg, ptr_r].each { |r| allocator.free_temp(r) }
            3.times { |i| allocator.free_temp((seq_base + i).to_u8) }
            return dest
          end

          if clean_vtype == "Hash"
            h_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
            k_reg = compile_node(node.args[0], allocator, instructions, fn)
            v_reg = compile_node(node.args[1], allocator, instructions, fn)
            seq_base = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq_base, h_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, k_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 2).to_u8, v_reg, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::HashSet))
            [h_reg, k_reg, v_reg].each { |r| allocator.free_temp(r) }
            3.times { |i| allocator.free_temp((seq_base + i).to_u8) }
            return dest
          end
        end

        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        idx_reg = compile_node(node.args[0], allocator, instructions, fn)
        val_reg = compile_node(node.args[1], allocator, instructions, fn)
        seq_base = allocator.alloc_contiguous(3)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, idx_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 2).to_u8, val_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::ArraySet))
        [arr_reg, idx_reg, val_reg].each { |r| allocator.free_temp(r) }
        3.times { |i| allocator.free_temp((seq_base + i).to_u8) }
        return dest
      end

      # --- 5. Hash Methods: has_key?, keys, values, fetch ---
      if node.name == "has_key?" && node.obj && node.args.size == 1
        h_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        k_reg = compile_node(node.args[0], allocator, instructions, fn)
        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, h_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, k_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::HashHasKey))
        [h_reg, k_reg, seq_base, (seq_base + 1).to_u8].each { |r| allocator.free_temp(r) }
        return dest
      end

      if (node.name == "keys" || node.name == "values") && node.obj && node.args.empty?
        h_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        op_id = node.name == "keys" ? NativeId::HashKeys : NativeId::HashValues
        instructions << Instruction.new(Instruction.call_native_raw(dest, h_reg, op_id))
        allocator.free_temp(h_reg)
        return dest
      end

      if node.name == "fetch" && node.obj && (node.args.size == 2 || (node.args.size == 1 && node.block))
        is_hash_recv = recv_type.try { |rt| rt.starts_with?("Hash") || rt.starts_with?("NamedTuple") } == true
        if is_hash_recv
          h_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          k_reg = compile_node(node.args[0], allocator, instructions, fn)
          has_r = allocator.alloc_temp
          seq_base = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, h_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, k_reg, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(has_r, seq_base, NativeId::HashHasKey))
          j_miss = instructions.size
          instructions << Instruction.encode_jump_if_false(has_r, 0_i16)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, h_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, k_reg, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::HashGet))
          j_done = instructions.size
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
          instructions[j_miss] = Instruction.encode_jump_if_false(has_r, (instructions.size - j_miss - 1).to_i16)
          def_r = if blk = node.block
                    bind_block_arg(blk, 0, k_reg, infer_expr_type(node.args[0]), allocator, instructions, fn)
                    compile_block_body(blk.body, allocator, instructions, fn)
                  else
                    compile_node(node.args[1], allocator, instructions, fn)
                  end
          instructions << Instruction.encode_abc(Opcode::Move, dest, def_r, 0_u8)
          allocator.free_temp(def_r)
          instructions[j_done] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - j_done - 1).to_i16)
          [h_reg, k_reg, has_r, seq_base, (seq_base + 1).to_u8].each { |r| allocator.free_temp(r) }
          return dest
        end
      end

      # --- 7. Core Array / Collection Operations ---
      if (node.name == "push" || node.name == "<<") && node.obj && node.args.size == 1
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        raw_val_reg = compile_node(node.args[0], allocator, instructions, fn)
        elem_t = infer_expr_type(node.args[0]) || unwrap_element_type(recv_type)
        val_reg = if should_copy_struct_rhs?(node.args[0], elem_t)
                    cp = emit_native_call(NativeId::StructCopy, [raw_val_reg], allocator, instructions)
                    allocator.free_temp(raw_val_reg)
                    cp
                  else
                    raw_val_reg
                  end
        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, val_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::ArrayPush))
        [arr_reg, val_reg, seq_base, (seq_base + 1).to_u8].each { |r| allocator.free_temp(r) }
        return dest
      end

      if node.name == "pop" && node.obj && node.args.empty?
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        instructions << Instruction.new(Instruction.call_native_raw(dest, arr_reg, NativeId::ArrayPop))
        allocator.free_temp(arr_reg)
        return dest
      end

      if node.name == "delete_at" && node.obj && node.args.size == 1
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        idx_reg = compile_node(node.args[0], allocator, instructions, fn)
        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, idx_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::ArrayDeleteAt))
        [arr_reg, idx_reg, seq_base, (seq_base + 1).to_u8].each { |r| allocator.free_temp(r) }
        return dest
      end

      if node.name == "delete" && node.obj && node.args.size == 1
        if recv_type.try(&.starts_with?("Hash")) == true
          h_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          k_reg = compile_node(node.args[0], allocator, instructions, fn)
          seq_base = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, h_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, k_reg, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::HashDelete))
          [h_reg, k_reg, seq_base, (seq_base + 1).to_u8].each { |r| allocator.free_temp(r) }
          return dest
        else
          # Array#delete(val): remove all elements equal to val and return deleted value (or nil)
          arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          target_r = compile_node(node.args[0], allocator, instructions, fn)
          instructions << Instruction.encode_load_nil(dest)
          i_r = allocator.alloc_temp
          sz_r = allocator.alloc_temp
          cond_r = allocator.alloc_temp
          el_r = allocator.alloc_temp
          one_r = allocator.alloc_temp
          instructions << Instruction.encode_load_int(i_r, 0_u16)
          instructions << Instruction.encode_load_int(one_r, 1_u16)
          l_st = instructions.size
          instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, sz_r)
          j_ex = instructions.size
          instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)
          seq_b = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_b, arr_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_b + 1).to_u8, i_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(el_r, seq_b, NativeId::ArrayGet))
          instructions << Instruction.encode_cmp(CompareSubOp::Eq, cond_r, el_r, target_r)
          j_nomatch = instructions.size
          instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)
          instructions << Instruction.encode_abc(Opcode::Move, seq_b, arr_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_b + 1).to_u8, i_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq_b, NativeId::ArrayDeleteAt))
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
          instructions[j_nomatch] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_nomatch - 1).to_i16)
          instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
          instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_ex - 1).to_i16)
          [arr_reg, target_r, i_r, sz_r, cond_r, el_r, one_r, seq_b, (seq_b + 1).to_u8].each { |r| allocator.free_temp(r) }
          return dest
        end
      end

      if (node.name == "size" || node.name == "length") && node.obj && node.args.empty?
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        instructions << Instruction.new(Instruction.call_native_raw(dest, arr_reg, NativeId::ArraySize))
        allocator.free_temp(arr_reg)
        return dest
      end

      if node.name == "clear" && node.obj && node.args.empty?
        is_io = recv_type.try { |ct| ct.includes?("Memory") || ct == "IO" } == true
        unless is_io
          arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          instructions << Instruction.new(Instruction.call_native_raw(dest, arr_reg, NativeId::ArrayClear))
          allocator.free_temp(arr_reg)
          return dest
        end
      end

      if node.name == "sample" && node.obj && node.args.size <= 1
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        sz_r = allocator.alloc_temp
        zero_r = allocator.alloc_temp
        gt_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
        instructions << Instruction.encode_load_int(zero_r, 0_u16)
        instructions << Instruction.encode_load_nil(dest)
        instructions << Instruction.encode_cmp(CompareSubOp::Gt, gt_r, sz_r, zero_r)
        j_empty = instructions.size
        instructions << Instruction.encode_jump_if_false(gt_r, 0_i16)

        idx_r = allocator.alloc_temp
        if rng_arg = node.args.first?
          # Call `rng.rand(sz)` if custom RNG provided
          tmp_sz_var = "__smp_sz_#{instructions.size}"
          sz_loc = allocator.allocate_local(tmp_sz_var)
          @var_types[tmp_sz_var] = "Int32"
          instructions << Instruction.encode_abc(Opcode::Move, sz_loc, sz_r, 0_u8)
          rcall = Crystal::Call.new(rng_arg.clone, "rand", [Crystal::Var.new(tmp_sz_var).as(Crystal::ASTNode)])
          r_out = compile_node(rcall, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, idx_r, r_out, 0_u8)
          allocator.free_temp(r_out)
        else
          seed_r = allocator.alloc_temp
          mask_r = emit_int32_const_reg(0x7FFF_FFFF, allocator, instructions)
          instructions << Instruction.new(Instruction.call_native_raw(seed_r, zero_r, NativeId::RtcSeed))
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, seed_r, seed_r, mask_r)
          instructions << Instruction.encode_rrr(Opcode::DivMod, DivModSubOp::ModS32.value, idx_r, seed_r, sz_r)
          allocator.free_temp(seed_r)
          allocator.free_temp(mask_r)
        end

        seq_b = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_b, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_b + 1).to_u8, idx_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_b, NativeId::ArrayGet))
        instructions[j_empty] = Instruction.encode_jump_if_false(gt_r, (instructions.size - j_empty - 1).to_i16)
        [arr_reg, sz_r, zero_r, gt_r, idx_r, seq_b, (seq_b + 1).to_u8].each { |r| allocator.free_temp(r) }
        return dest
      end

      if node.name == "first" && node.obj && node.args.empty?
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        zero_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(zero_reg, 0_u16)
        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, zero_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::ArrayGet))
        [arr_reg, zero_reg, seq_base, (seq_base + 1).to_u8].each { |r| allocator.free_temp(r) }
        return dest
      end

      if node.name == "last" && node.obj && node.args.empty?
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        sz_reg = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(sz_reg, arr_reg, NativeId::ArraySize))
        one_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(one_reg, 1_u16)
        idx_reg = allocator.alloc_temp
        instructions << Instruction.encode_abc(Opcode::Sub, idx_reg, sz_reg, one_reg)
        allocator.free_temp(sz_reg)
        allocator.free_temp(one_reg)

        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, idx_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::ArrayGet))
        [arr_reg, idx_reg, seq_base, (seq_base + 1).to_u8].each { |r| allocator.free_temp(r) }
        return dest
      end

      if node.name == "empty?" && node.obj && node.args.empty?
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        sz_reg = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(sz_reg, arr_reg, NativeId::ArraySize))
        zero_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(zero_reg, 0_u16)
        instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, sz_reg, zero_reg)
        [arr_reg, sz_reg, zero_reg].each { |r| allocator.free_temp(r) }
        return dest
      end

      if node.name == "reverse!" && node.obj && node.args.empty?
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        instructions << Instruction.encode_abc(Opcode::Move, dest, arr_reg, 0_u8)
        sz_r = allocator.alloc_temp
        lo_r = allocator.alloc_temp
        hi_r = allocator.alloc_temp
        one_r = allocator.alloc_temp
        cond_r = allocator.alloc_temp
        va_r = allocator.alloc_temp
        vb_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
        instructions << Instruction.encode_load_int(lo_r, 0_u16)
        instructions << Instruction.encode_load_int(one_r, 1_u16)
        instructions << Instruction.encode_abc(Opcode::Sub, hi_r, sz_r, one_r)
        l_st = instructions.size
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, lo_r, hi_r)
        j_ex = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

        seq_g = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_g, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, lo_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(va_r, seq_g, NativeId::ArrayGet))
        instructions << Instruction.encode_abc(Opcode::Move, seq_g, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, hi_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(vb_r, seq_g, NativeId::ArrayGet))
        allocator.free_temp(seq_g)
        allocator.free_temp((seq_g + 1).to_u8)

        seq_s = allocator.alloc_contiguous(3)
        dummy = allocator.alloc_temp
        instructions << Instruction.encode_abc(Opcode::Move, seq_s, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_s + 1).to_u8, lo_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_s + 2).to_u8, vb_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_s, NativeId::ArraySet))
        instructions << Instruction.encode_abc(Opcode::Move, seq_s, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_s + 1).to_u8, hi_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_s + 2).to_u8, va_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_s, NativeId::ArraySet))
        allocator.free_temp(dummy)
        3.times { |i| allocator.free_temp((seq_s + i).to_u8) }

        instructions << Instruction.encode_abc(Opcode::Add, lo_r, lo_r, one_r)
        instructions << Instruction.encode_abc(Opcode::Sub, hi_r, hi_r, one_r)
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
        instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_ex - 1).to_i16)
        [arr_reg, sz_r, lo_r, hi_r, one_r, cond_r, va_r, vb_r].each { |r| allocator.free_temp(r) }
        return dest
      end

      if node.name == "sort!" && node.obj && node.args.empty?
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        if block = node.block
          # Custom block comparator insertion sort: arr.sort! { |a, b| a <=> b }
          elem_t = unwrap_element_type(recv_type)
          instructions << Instruction.encode_abc(Opcode::Move, dest, arr_reg, 0_u8)
          sz_r = allocator.alloc_temp
          i_r = allocator.alloc_temp
          j_r = allocator.alloc_temp
          one_r = allocator.alloc_temp
          zero_r = allocator.alloc_temp
          cond_r = allocator.alloc_temp
          key_r = allocator.alloc_temp
          prev_r = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
          instructions << Instruction.encode_load_int(i_r, 1_u16)
          instructions << Instruction.encode_load_int(one_r, 1_u16)
          instructions << Instruction.encode_load_int(zero_r, 0_u16)
          l_i = instructions.size
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, sz_r)
          j_i_ex = instructions.size
          instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

          seq_g = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_g, arr_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, i_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(key_r, seq_g, NativeId::ArrayGet))
          allocator.free_temp(seq_g)
          allocator.free_temp((seq_g + 1).to_u8)
          instructions << Instruction.encode_abc(Opcode::Sub, j_r, i_r, one_r)

          l_j = instructions.size
          instructions << Instruction.encode_cmp(CompareSubOp::Ge, cond_r, j_r, zero_r)
          j_place = instructions.size
          instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)
          seq_g2 = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_g2, arr_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_g2 + 1).to_u8, j_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(prev_r, seq_g2, NativeId::ArrayGet))
          allocator.free_temp(seq_g2)
          allocator.free_temp((seq_g2 + 1).to_u8)

          bind_block_arg(block, 0, prev_r, elem_t, allocator, instructions, fn)
          bind_block_arg(block, 1, key_r, elem_t, allocator, instructions, fn)
          cmp_val = compile_block_body(block.body, allocator, instructions, fn)
          instructions << Instruction.encode_cmp(CompareSubOp::Gt, cond_r, cmp_val, zero_r)
          allocator.free_temp(cmp_val)
          j_place2 = instructions.size
          instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

          jp1_r = allocator.alloc_temp
          instructions << Instruction.encode_abc(Opcode::Add, jp1_r, j_r, one_r)
          seq_s = allocator.alloc_contiguous(3)
          dummy = allocator.alloc_temp
          instructions << Instruction.encode_abc(Opcode::Move, seq_s, arr_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_s + 1).to_u8, jp1_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_s + 2).to_u8, prev_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_s, NativeId::ArraySet))
          allocator.free_temp(dummy)
          allocator.free_temp(jp1_r)
          3.times { |k| allocator.free_temp((seq_s + k).to_u8) }

          instructions << Instruction.encode_abc(Opcode::Sub, j_r, j_r, one_r)
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_j - instructions.size - 1).to_i16)

          place_pos = instructions.size
          instructions[j_place] = Instruction.encode_jump_if_false(cond_r, (place_pos - j_place - 1).to_i16)
          instructions[j_place2] = Instruction.encode_jump_if_false(cond_r, (place_pos - j_place2 - 1).to_i16)

          jp1_r2 = allocator.alloc_temp
          instructions << Instruction.encode_abc(Opcode::Add, jp1_r2, j_r, one_r)
          seq_s2 = allocator.alloc_contiguous(3)
          dummy2 = allocator.alloc_temp
          instructions << Instruction.encode_abc(Opcode::Move, seq_s2, arr_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_s2 + 1).to_u8, jp1_r2, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_s2 + 2).to_u8, key_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dummy2, seq_s2, NativeId::ArraySet))
          allocator.free_temp(dummy2)
          allocator.free_temp(jp1_r2)
          3.times { |k| allocator.free_temp((seq_s2 + k).to_u8) }

          instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_i - instructions.size - 1).to_i16)
          instructions[j_i_ex] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_i_ex - 1).to_i16)
          [arr_reg, sz_r, i_r, j_r, one_r, zero_r, cond_r, key_r, prev_r].each { |r| allocator.free_temp(r) }
          return dest
        else
          instructions << Instruction.new(Instruction.call_native_raw(dest, arr_reg, NativeId::ArraySort))
          allocator.free_temp(arr_reg)
          return dest
        end
      end

      if node.name == "compact" && node.obj && node.args.empty?
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        sz_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
        cap_r = allocator.alloc_temp
        instructions << Instruction.encode_abc(Opcode::Move, cap_r, sz_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dest, cap_r, NativeId::ArrayNew))
        allocator.free_temp(cap_r)

        i_r = allocator.alloc_temp
        one_r = allocator.alloc_temp
        cond_r = allocator.alloc_temp
        el_r = allocator.alloc_temp
        instructions << Instruction.encode_load_int(i_r, 0_u16)
        instructions << Instruction.encode_load_int(one_r, 1_u16)
        l_st = instructions.size
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, sz_r)
        j_ex = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)
        seq_b = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_b, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_b + 1).to_u8, i_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(el_r, seq_b, NativeId::ArrayGet))
        j_skip = instructions.size
        instructions << Instruction.encode_jump_if_false(el_r, 0_i16)
        instructions << Instruction.encode_abc(Opcode::Move, seq_b, dest, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_b + 1).to_u8, el_r, 0_u8)
        dummy = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_b, NativeId::ArrayPush))
        allocator.free_temp(dummy)
        instructions[j_skip] = Instruction.encode_jump_if_false(el_r, (instructions.size - j_skip - 1).to_i16)
        instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
        instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_ex - 1).to_i16)
        [arr_reg, sz_r, i_r, one_r, cond_r, el_r, seq_b, (seq_b + 1).to_u8].each { |r| allocator.free_temp(r) }
        return dest
      end

      if node.name == "join" && node.obj && node.args.size <= 1
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        sep_reg = if node.args.size == 1
                    compile_node(node.args[0], allocator, instructions, fn)
                  else
                    sr = allocator.alloc_temp
                    s_idx = add_string("")
                    c_idx = add_constant(ConstValue.new(ConstType::String, int_val: s_idx, str_val: ""))
                    instructions << Instruction.encode_ab_imm(Opcode::LoadConst, sr, c_idx.to_u16)
                    sr
                  end
        elem_t = unwrap_element_type(recv_type)
        io_r = allocator.alloc_temp
        cap_r = allocator.alloc_temp
        instructions << Instruction.encode_load_int(cap_r, 64_u16)
        instructions << Instruction.new(Instruction.call_native_raw(io_r, cap_r, NativeId::MemoryIONew))
        allocator.free_temp(cap_r)

        sz_r = allocator.alloc_temp
        i_r = allocator.alloc_temp
        zero_r = allocator.alloc_temp
        one_r = allocator.alloc_temp
        cond_r = allocator.alloc_temp
        el_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
        instructions << Instruction.encode_load_int(i_r, 0_u16)
        instructions << Instruction.encode_load_int(zero_r, 0_u16)
        instructions << Instruction.encode_load_int(one_r, 1_u16)
        l_st = instructions.size
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, sz_r)
        j_ex = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

        instructions << Instruction.encode_cmp(CompareSubOp::Gt, cond_r, i_r, zero_r)
        j_nosep = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)
        seq_w = allocator.alloc_contiguous(2)
        dummy_w = allocator.alloc_temp
        instructions << Instruction.encode_abc(Opcode::Move, seq_w, io_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_w + 1).to_u8, sep_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dummy_w, seq_w, NativeId::MemoryIOWrite))
        allocator.free_temp(dummy_w)
        allocator.free_temp(seq_w)
        allocator.free_temp((seq_w + 1).to_u8)
        instructions[j_nosep] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_nosep - 1).to_i16)

        seq_g = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_g, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, i_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(el_r, seq_g, NativeId::ArrayGet))
        allocator.free_temp(seq_g)
        allocator.free_temp((seq_g + 1).to_u8)

        str_el = if is_string_type?(elem_t)
                   sr = allocator.alloc_temp
                   instructions << Instruction.encode_abc(Opcode::Move, sr, el_r, 0_u8)
                   sr
                 else
                   hint = is_bool_type?(elem_t) ? 2_u16 : (is_float_type?(elem_t) ? 1_u16 : 0_u16)
                   val_copy = allocator.alloc_temp
                   instructions << Instruction.encode_abc(Opcode::Move, val_copy, el_r, 0_u8)
                   emit_to_string(val_copy, hint, allocator, instructions)
                 end
        seq_w2 = allocator.alloc_contiguous(2)
        dummy_w2 = allocator.alloc_temp
        instructions << Instruction.encode_abc(Opcode::Move, seq_w2, io_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_w2 + 1).to_u8, str_el, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dummy_w2, seq_w2, NativeId::MemoryIOWrite))
        allocator.free_temp(dummy_w2)
        allocator.free_temp(str_el)
        allocator.free_temp(seq_w2)
        allocator.free_temp((seq_w2 + 1).to_u8)

        instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
        instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_ex - 1).to_i16)

        instructions << Instruction.new(Instruction.call_native_raw(dest, io_r, NativeId::MemoryIOToS))
        free_d = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(free_d, io_r, NativeId::PointerFree))
        [arr_reg, sep_reg, io_r, sz_r, i_r, zero_r, one_r, cond_r, el_r, free_d].each { |r| allocator.free_temp(r) }
        return dest
      end

      if (node.name == "inspect" || node.name == "to_s") && node.obj && node.args.empty? && recv_type.try(&.starts_with?("Array")) == true
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        sep_reg = allocator.alloc_temp
        sep_c = add_constant(ConstValue.new(ConstType::String, int_val: add_string(", "), str_val: ", "))
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, sep_reg, sep_c.to_u16)

        lbr_reg = allocator.alloc_temp
        lbr_c = add_constant(ConstValue.new(ConstType::String, int_val: add_string("["), str_val: "["))
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, lbr_reg, lbr_c.to_u16)

        rbr_reg = allocator.alloc_temp
        rbr_c = add_constant(ConstValue.new(ConstType::String, int_val: add_string("]"), str_val: "]"))
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, rbr_reg, rbr_c.to_u16)

        elem_t = unwrap_element_type(recv_type)
        io_r = allocator.alloc_temp
        cap_r = allocator.alloc_temp
        instructions << Instruction.encode_load_int(cap_r, 64_u16)
        instructions << Instruction.new(Instruction.call_native_raw(io_r, cap_r, NativeId::MemoryIONew))
        allocator.free_temp(cap_r)

        seq_open = allocator.alloc_contiguous(2)
        dummy_open = allocator.alloc_temp
        instructions << Instruction.encode_abc(Opcode::Move, seq_open, io_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_open + 1).to_u8, lbr_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dummy_open, seq_open, NativeId::MemoryIOWrite))
        [dummy_open, seq_open, (seq_open + 1).to_u8, lbr_reg].each { |r| allocator.free_temp(r) }

        sz_r = allocator.alloc_temp
        i_r = allocator.alloc_temp
        zero_r = allocator.alloc_temp
        one_r = allocator.alloc_temp
        cond_r = allocator.alloc_temp
        el_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
        instructions << Instruction.encode_load_int(i_r, 0_u16)
        instructions << Instruction.encode_load_int(zero_r, 0_u16)
        instructions << Instruction.encode_load_int(one_r, 1_u16)
        l_st = instructions.size
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, sz_r)
        j_ex = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

        instructions << Instruction.encode_cmp(CompareSubOp::Gt, cond_r, i_r, zero_r)
        j_nosep = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)
        seq_w = allocator.alloc_contiguous(2)
        dummy_w = allocator.alloc_temp
        instructions << Instruction.encode_abc(Opcode::Move, seq_w, io_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_w + 1).to_u8, sep_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dummy_w, seq_w, NativeId::MemoryIOWrite))
        [dummy_w, seq_w, (seq_w + 1).to_u8].each { |r| allocator.free_temp(r) }
        instructions[j_nosep] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_nosep - 1).to_i16)

        seq_g = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_g, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, i_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(el_r, seq_g, NativeId::ArrayGet))
        [seq_g, (seq_g + 1).to_u8].each { |r| allocator.free_temp(r) }

        str_el = if is_string_type?(elem_t)
                   sr = allocator.alloc_temp
                   instructions << Instruction.encode_abc(Opcode::Move, sr, el_r, 0_u8)
                   sr
                 else
                   hint = is_bool_type?(elem_t) ? 2_u16 : (is_float_type?(elem_t) ? 1_u16 : 0_u16)
                   val_copy = allocator.alloc_temp
                   instructions << Instruction.encode_abc(Opcode::Move, val_copy, el_r, 0_u8)
                   emit_to_string(val_copy, hint, allocator, instructions)
                 end
        seq_w2 = allocator.alloc_contiguous(2)
        dummy_w2 = allocator.alloc_temp
        instructions << Instruction.encode_abc(Opcode::Move, seq_w2, io_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_w2 + 1).to_u8, str_el, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dummy_w2, seq_w2, NativeId::MemoryIOWrite))
        [dummy_w2, str_el, seq_w2, (seq_w2 + 1).to_u8].each { |r| allocator.free_temp(r) }

        instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
        instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_ex - 1).to_i16)

        seq_close = allocator.alloc_contiguous(2)
        dummy_close = allocator.alloc_temp
        instructions << Instruction.encode_abc(Opcode::Move, seq_close, io_r, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_close + 1).to_u8, rbr_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dummy_close, seq_close, NativeId::MemoryIOWrite))
        [dummy_close, seq_close, (seq_close + 1).to_u8, rbr_reg].each { |r| allocator.free_temp(r) }

        instructions << Instruction.new(Instruction.call_native_raw(dest, io_r, NativeId::MemoryIOToS))
        free_d = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(free_d, io_r, NativeId::PointerFree))
        [arr_reg, sep_reg, io_r, sz_r, i_r, zero_r, one_r, cond_r, el_r, free_d].each { |r| allocator.free_temp(r) }
        return dest
      end

      compile_enumerable_call(node, allocator, instructions, fn, dest, obj_str, recv_type, clean_obj_str)
    end
  end
end
