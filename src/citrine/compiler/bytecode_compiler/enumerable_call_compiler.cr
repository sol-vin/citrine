require "compiler/crystal/syntax"
require "./types"
require "../opcode"
require "../register_alloc"

module Citrine
  class BytecodeCompiler
    private def compile_enumerable_call(
      node : Crystal::Call,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
      dest : UInt8,
      obj_str : String,
      recv_type : String?,
      clean_obj_str : String,
    ) : UInt8?
      # --- 8. Enumerable Predicates, Aggregations & In-Place Mutations on Array / Slice ---
      if (node.name == "reject!" || node.name == "select!") && node.obj && node.args.empty? && (block = node.block)
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        elem_t = unwrap_element_type(recv_type)
        instructions << Instruction.encode_abc(Opcode::Move, dest, arr_reg, 0_u8)

        brk_scope = BreakScope.new(dest, @unwind_stack.size)
        @break_scopes.push(brk_scope)

        sz_r = allocator.alloc_temp
        i_r = allocator.alloc_temp
        one_r = allocator.alloc_temp
        cond_r = allocator.alloc_temp
        el_r = allocator.alloc_temp
        instructions << Instruction.encode_load_int(i_r, 0_u16)
        instructions << Instruction.encode_load_int(one_r, 1_u16)

        l_st = instructions.size
        instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, sz_r)
        j_ex = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

        seq_g = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_g, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, i_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(el_r, seq_g, NativeId::ArrayGet))
        allocator.free_temp(seq_g)
        allocator.free_temp((seq_g + 1).to_u8)

        nxt_scope = NextScope.new(nil, @unwind_stack.size)
        @next_scopes.push(nxt_scope)
        bind_block_arg(block, 0, el_r, elem_t, allocator, instructions, fn)
        pred_r = compile_block_body(block.body, allocator, instructions, fn)
        @next_scopes.pop
        nxt_pos = instructions.size
        nxt_scope.jumps.each { |nj| instructions[nj] = Instruction.encode_branch(Opcode::Jump, 0_u8, (nxt_pos - nj - 1).to_i16) }

        # For reject!, delete when pred_r is truthy; for select!, delete when pred_r is falsy!
        j_keep = instructions.size
        if node.name == "reject!"
          instructions << Instruction.encode_jump_if_false(pred_r, 0_i16)
        else
          instructions << Instruction.encode_jump_if_true(pred_r, 0_i16)
        end

        seq_d = allocator.alloc_contiguous(2)
        dummy_d = allocator.alloc_temp
        instructions << Instruction.encode_abc(Opcode::Move, seq_d, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_d + 1).to_u8, i_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dummy_d, seq_d, NativeId::ArrayDeleteAt))
        allocator.free_temp(dummy_d)
        allocator.free_temp(seq_d)
        allocator.free_temp((seq_d + 1).to_u8)
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)

        off_kp = (instructions.size - j_keep - 1).to_i16
        instructions[j_keep] = node.name == "reject!" ? Instruction.encode_jump_if_false(pred_r, off_kp) : Instruction.encode_jump_if_true(pred_r, off_kp)
        allocator.free_temp(pred_r)

        instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)

        @break_scopes.pop
        end_p = instructions.size
        instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (end_p - j_ex - 1).to_i16)
        brk_scope.jumps.each { |bj| instructions[bj] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - bj - 1).to_i16) }
        [arr_reg, sz_r, i_r, one_r, cond_r, el_r].each { |r| allocator.free_temp(r) }
        return dest
      end

      if node.name == "includes?" && node.obj && node.args.size == 1 && !is_string_type?(recv_type)
        if recv_type && @enums.has_key?(recv_type)
          lhs_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          rhs_r = compile_node(node.args[0], allocator, instructions, fn)
          zero_r = emit_int32_const_reg(0, allocator, instructions)
          is_z = allocator.alloc_temp
          and_r = allocator.alloc_temp
          instructions << Instruction.encode_cmp(CompareSubOp::Eq, is_z, rhs_r, zero_r)
          j_nz = instructions.size
          instructions << Instruction.encode_jump_if_false(is_z, 0_i16)
          instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, lhs_r, zero_r)
          j_done = instructions.size
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
          instructions[j_nz] = Instruction.encode_jump_if_false(is_z, (instructions.size - j_nz - 1).to_i16)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, and_r, lhs_r, rhs_r)
          instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, and_r, rhs_r)
          instructions[j_done] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - j_done - 1).to_i16)
          [lhs_r, rhs_r, zero_r, is_z, and_r].each { |r| allocator.free_temp(r) }
          return dest
        end
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        target_r = compile_node(node.args[0], allocator, instructions, fn)
        instructions << Instruction.encode_load_bool(dest, false)
        sz_r = allocator.alloc_temp
        i_r = allocator.alloc_temp
        one_r = allocator.alloc_temp
        cond_r = allocator.alloc_temp
        el_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
        instructions << Instruction.encode_load_int(i_r, 0_u16)
        instructions << Instruction.encode_load_int(one_r, 1_u16)
        l_st = instructions.size
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, sz_r)
        j_ex = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)
        seq_g = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_g, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, i_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(el_r, seq_g, NativeId::ArrayGet))
        allocator.free_temp(seq_g)
        allocator.free_temp((seq_g + 1).to_u8)
        instructions << Instruction.encode_cmp(CompareSubOp::Eq, cond_r, el_r, target_r)
        j_next = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)
        instructions << Instruction.encode_load_bool(dest, true)
        j_found = instructions.size
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
        instructions[j_next] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_next - 1).to_i16)
        instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
        end_p = instructions.size
        instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (end_p - j_ex - 1).to_i16)
        instructions[j_found] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - j_found - 1).to_i16)
        [arr_reg, target_r, sz_r, i_r, one_r, cond_r, el_r].each { |r| allocator.free_temp(r) }
        return dest
      end

      if node.name == "index" && node.obj && (node.args.size == 1 || (node.args.empty? && node.block)) && !is_string_type?(recv_type)
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        target_r = node.args.size == 1 ? compile_node(node.args[0], allocator, instructions, fn) : nil
        elem_t = unwrap_element_type(recv_type)
        instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, dest, 0x8000_u16)
        sz_r = allocator.alloc_temp
        i_r = allocator.alloc_temp
        one_r = allocator.alloc_temp
        cond_r = allocator.alloc_temp
        el_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
        instructions << Instruction.encode_load_int(i_r, 0_u16)
        instructions << Instruction.encode_load_int(one_r, 1_u16)
        l_st = instructions.size
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, sz_r)
        j_ex = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)
        seq_g = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_g, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, i_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(el_r, seq_g, NativeId::ArrayGet))
        allocator.free_temp(seq_g)
        allocator.free_temp((seq_g + 1).to_u8)

        pred_r = if blk = node.block
                   bind_block_arg(blk, 0, el_r, elem_t, allocator, instructions, fn)
                   compile_block_body(blk.body, allocator, instructions, fn)
                 else
                   pr = allocator.alloc_temp
                   instructions << Instruction.encode_cmp(CompareSubOp::Eq, pr, el_r, target_r.not_nil!)
                   pr
                 end
        j_next = instructions.size
        instructions << Instruction.encode_jump_if_false(pred_r, 0_i16)
        instructions << Instruction.encode_abc(Opcode::Move, dest, i_r, 0_u8)
        j_found = instructions.size
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
        instructions[j_next] = Instruction.encode_jump_if_false(pred_r, (instructions.size - j_next - 1).to_i16)
        allocator.free_temp(pred_r)
        instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
        end_p = instructions.size
        instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (end_p - j_ex - 1).to_i16)
        instructions[j_found] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - j_found - 1).to_i16)
        allocator.free_temp(target_r) if target_r
        [arr_reg, sz_r, i_r, one_r, cond_r, el_r].each { |r| allocator.free_temp(r) }
        return dest
      end

      if ["any?", "all?", "none?"].includes?(node.name) && node.obj && node.args.empty?
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        elem_t = unwrap_element_type(recv_type)
        default_bool = node.name == "any?" ? false : true
        early_bool = !default_bool
        instructions << Instruction.encode_load_bool(dest, default_bool)

        brk_scope = BreakScope.new(dest, @unwind_stack.size)
        @break_scopes.push(brk_scope)

        sz_r = allocator.alloc_temp
        i_r = allocator.alloc_temp
        one_r = allocator.alloc_temp
        cond_r = allocator.alloc_temp
        el_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
        instructions << Instruction.encode_load_int(i_r, 0_u16)
        instructions << Instruction.encode_load_int(one_r, 1_u16)
        l_st = instructions.size
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, sz_r)
        j_ex = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

        seq_g = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_g, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, i_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(el_r, seq_g, NativeId::ArrayGet))
        allocator.free_temp(seq_g)
        allocator.free_temp((seq_g + 1).to_u8)

        pred_r = if blk = node.block
                   bind_block_arg(blk, 0, el_r, elem_t, allocator, instructions, fn)
                   compile_block_body(blk.body, allocator, instructions, fn)
                 else
                   pr = allocator.alloc_temp
                   if is_always_truthy_type?(elem_t)
                     instructions << Instruction.encode_load_bool(pr, true)
                   else
                     instructions << Instruction.encode_abc(Opcode::Move, pr, el_r, 0_u8)
                   end
                   pr
                 end

        j_keep = instructions.size
        if node.name == "all?"
          instructions << Instruction.encode_jump_if_true(pred_r, 0_i16)
        else # any? or none? stop early when pred_r is truthy!
          instructions << Instruction.encode_jump_if_false(pred_r, 0_i16)
        end
        instructions << Instruction.encode_load_bool(dest, early_bool)
        j_early = instructions.size
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
        off_kp = (instructions.size - j_keep - 1).to_i16
        instructions[j_keep] = node.name == "all?" ? Instruction.encode_jump_if_true(pred_r, off_kp) : Instruction.encode_jump_if_false(pred_r, off_kp)
        allocator.free_temp(pred_r)

        instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
        @break_scopes.pop
        end_p = instructions.size
        instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (end_p - j_ex - 1).to_i16)
        instructions[j_early] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - j_early - 1).to_i16)
        brk_scope.jumps.each { |bj| instructions[bj] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - bj - 1).to_i16) }
        [arr_reg, sz_r, i_r, one_r, cond_r, el_r].each { |r| allocator.free_temp(r) }
        return dest
      end

      if node.name == "find" && node.obj && (block = node.block)
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        elem_t = unwrap_element_type(recv_type)
        if node.args.size >= 1
          def_r = compile_node(node.args[0], allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, def_r, 0_u8)
          allocator.free_temp(def_r)
        else
          instructions << Instruction.encode_load_nil(dest)
        end

        brk_scope = BreakScope.new(dest, @unwind_stack.size)
        @break_scopes.push(brk_scope)

        sz_r = allocator.alloc_temp
        i_r = allocator.alloc_temp
        one_r = allocator.alloc_temp
        cond_r = allocator.alloc_temp
        el_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
        instructions << Instruction.encode_load_int(i_r, 0_u16)
        instructions << Instruction.encode_load_int(one_r, 1_u16)
        l_st = instructions.size
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, sz_r)
        j_ex = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

        seq_g = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_g, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, i_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(el_r, seq_g, NativeId::ArrayGet))
        allocator.free_temp(seq_g)
        allocator.free_temp((seq_g + 1).to_u8)

        bind_block_arg(block, 0, el_r, elem_t, allocator, instructions, fn)
        pred_r = compile_block_body(block.body, allocator, instructions, fn)
        j_next = instructions.size
        instructions << Instruction.encode_jump_if_false(pred_r, 0_i16)
        allocator.free_temp(pred_r)
        instructions << Instruction.encode_abc(Opcode::Move, dest, el_r, 0_u8)
        j_found = instructions.size
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
        instructions[j_next] = Instruction.encode_jump_if_false(pred_r, (instructions.size - j_next - 1).to_i16)

        instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
        @break_scopes.pop
        end_p = instructions.size
        instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (end_p - j_ex - 1).to_i16)
        instructions[j_found] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - j_found - 1).to_i16)
        brk_scope.jumps.each { |bj| instructions[bj] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - bj - 1).to_i16) }
        [arr_reg, sz_r, i_r, one_r, cond_r, el_r].each { |r| allocator.free_temp(r) }
        return dest
      end

      if node.name == "count" && node.obj
        if node.args.empty? && node.block.nil?
          arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          instructions << Instruction.new(Instruction.call_native_raw(dest, arr_reg, NativeId::ArraySize))
          allocator.free_temp(arr_reg)
          return dest
        elsif node.args.size == 1 || (node.args.empty? && node.block)
          arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          target_r = node.args.size == 1 ? compile_node(node.args[0], allocator, instructions, fn) : nil
          elem_t = unwrap_element_type(recv_type)
          instructions << Instruction.encode_load_int(dest, 0_u16)
          brk_scope = BreakScope.new(dest, @unwind_stack.size)
          @break_scopes.push(brk_scope)

          sz_r = allocator.alloc_temp
          i_r = allocator.alloc_temp
          one_r = allocator.alloc_temp
          cond_r = allocator.alloc_temp
          el_r = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
          instructions << Instruction.encode_load_int(i_r, 0_u16)
          instructions << Instruction.encode_load_int(one_r, 1_u16)
          l_st = instructions.size
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, sz_r)
          j_ex = instructions.size
          instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

          seq_g = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_g, arr_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, i_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(el_r, seq_g, NativeId::ArrayGet))
          allocator.free_temp(seq_g)
          allocator.free_temp((seq_g + 1).to_u8)

          pred_r = if blk = node.block
                     bind_block_arg(blk, 0, el_r, elem_t, allocator, instructions, fn)
                     compile_block_body(blk.body, allocator, instructions, fn)
                   else
                     pr = allocator.alloc_temp
                     instructions << Instruction.encode_cmp(CompareSubOp::Eq, pr, el_r, target_r.not_nil!)
                     pr
                   end
          j_skip = instructions.size
          instructions << Instruction.encode_jump_if_false(pred_r, 0_i16)
          instructions << Instruction.encode_abc(Opcode::Add, dest, dest, one_r)
          instructions[j_skip] = Instruction.encode_jump_if_false(pred_r, (instructions.size - j_skip - 1).to_i16)
          allocator.free_temp(pred_r)

          instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
          @break_scopes.pop
          end_p = instructions.size
          instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (end_p - j_ex - 1).to_i16)
          brk_scope.jumps.each { |bj| instructions[bj] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - bj - 1).to_i16) }
          allocator.free_temp(target_r) if target_r
          [arr_reg, sz_r, i_r, one_r, cond_r, el_r].each { |r| allocator.free_temp(r) }
          return dest
        end
      end

      if node.name == "sum" && node.obj && node.args.size <= 1
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        elem_t = unwrap_element_type(recv_type)
        is_flt = is_float_type?(elem_t) || (node.args.size == 1 && is_float_type?(infer_expr_type(node.args[0])))
        if node.args.size == 1
          init_r = compile_node(node.args[0], allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, init_r, 0_u8)
          allocator.free_temp(init_r)
        else
          instructions << Instruction.encode_load_int(dest, 0_u16) # 0 == 0.0_f32 in IEEE-754!
        end

        brk_scope = BreakScope.new(dest, @unwind_stack.size)
        @break_scopes.push(brk_scope)

        sz_r = allocator.alloc_temp
        i_r = allocator.alloc_temp
        one_r = allocator.alloc_temp
        cond_r = allocator.alloc_temp
        el_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
        instructions << Instruction.encode_load_int(i_r, 0_u16)
        instructions << Instruction.encode_load_int(one_r, 1_u16)
        l_st = instructions.size
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, sz_r)
        j_ex = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

        seq_g = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_g, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, i_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(el_r, seq_g, NativeId::ArrayGet))
        allocator.free_temp(seq_g)
        allocator.free_temp((seq_g + 1).to_u8)

        term_r = if blk = node.block
                   bind_block_arg(blk, 0, el_r, elem_t, allocator, instructions, fn)
                   compile_block_body(blk.body, allocator, instructions, fn)
                 else
                   el_r
                 end
        if is_flt
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fadd.value, dest, dest, term_r)
        else
          instructions << Instruction.encode_abc(Opcode::Add, dest, dest, term_r)
        end
        allocator.free_temp(term_r) if node.block

        instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
        @break_scopes.pop
        end_p = instructions.size
        instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (end_p - j_ex - 1).to_i16)
        brk_scope.jumps.each { |bj| instructions[bj] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - bj - 1).to_i16) }
        [arr_reg, sz_r, i_r, one_r, cond_r, el_r].each { |r| allocator.free_temp(r) }
        return dest
      end

      if (node.name == "min" || node.name == "max") && node.obj && node.args.empty? && node.block.nil? &&
         obj_str != "Math" && obj_str != "Citrine::Math" &&
         recv_type != "BoundingBox" && recv_type != "Citrine::BoundingBox" &&
         !(obj_str == "bounds" || obj_str.ends_with?(".bounds"))
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        elem_t = unwrap_element_type(recv_type)
        is_flt = is_float_type?(elem_t)
        instructions << Instruction.encode_load_nil(dest)
        sz_r = allocator.alloc_temp
        zero_r = allocator.alloc_temp
        one_r = allocator.alloc_temp
        i_r = allocator.alloc_temp
        cond_r = allocator.alloc_temp
        el_r = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(sz_r, arr_reg, NativeId::ArraySize))
        instructions << Instruction.encode_load_int(zero_r, 0_u16)
        instructions << Instruction.encode_load_int(one_r, 1_u16)
        instructions << Instruction.encode_cmp(CompareSubOp::Gt, cond_r, sz_r, zero_r)
        j_empty = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

        seq_g0 = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_g0, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_g0 + 1).to_u8, zero_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_g0, NativeId::ArrayGet))
        allocator.free_temp(seq_g0)
        allocator.free_temp((seq_g0 + 1).to_u8)

        instructions << Instruction.encode_load_int(i_r, 1_u16)
        l_st = instructions.size
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, sz_r)
        j_ex = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

        seq_g = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_g, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_g + 1).to_u8, i_r, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(el_r, seq_g, NativeId::ArrayGet))
        allocator.free_temp(seq_g)
        allocator.free_temp((seq_g + 1).to_u8)

        if is_flt
          diff_r = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsub.value, diff_r, el_r, dest)
          instructions << Instruction.encode_cmp(node.name == "min" ? CompareSubOp::Lt : CompareSubOp::Gt, cond_r, diff_r, zero_r)
          allocator.free_temp(diff_r)
        else
          seq_c = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_c, el_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_c + 1).to_u8, dest, 0_u8)
          cmp_v = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(cmp_v, seq_c, NativeId::SpaceshipCmp))
          instructions << Instruction.encode_cmp(node.name == "min" ? CompareSubOp::Lt : CompareSubOp::Gt, cond_r, cmp_v, zero_r)
          allocator.free_temp(cmp_v)
          allocator.free_temp(seq_c)
          allocator.free_temp((seq_c + 1).to_u8)
        end
        j_keep = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)
        instructions << Instruction.encode_abc(Opcode::Move, dest, el_r, 0_u8)
        instructions[j_keep] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_keep - 1).to_i16)

        instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
        end_p = instructions.size
        instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (end_p - j_ex - 1).to_i16)
        instructions[j_empty] = Instruction.encode_jump_if_false(cond_r, (end_p - j_empty - 1).to_i16)
        [arr_reg, sz_r, zero_r, one_r, i_r, cond_r, el_r].each { |r| allocator.free_temp(r) }
        return dest
      end

      # --- 9. Block Iterators: Hash#each, Slice#each, Array#each, each_index, each_with_index, map, select, reject ---
      if node.name == "each" && node.obj && (block = node.block)
        # Hash / NamedTuple each: h.each { |k, v| ... } or h.each { |(k, v)| ... }
        if recv_type.try { |rt| rt.starts_with?("Hash") || rt.starts_with?("NamedTuple") } == true
          kv_types = hash_key_val_types(recv_type)
          k_type = kv_types.try(&.[0]) || (recv_type.try(&.starts_with?("NamedTuple")) ? "String" : nil)
          v_type = kv_types.try(&.[1])
          h_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          keys_reg = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(keys_reg, h_reg, NativeId::HashKeys))
          sz_r = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(sz_r, keys_reg, NativeId::ArraySize))
          i_r = allocator.alloc_temp
          cond_r = allocator.alloc_temp
          k_r = allocator.alloc_temp
          v_r = allocator.alloc_temp
          instructions << Instruction.encode_load_int(i_r, 0_u16)
          instructions << Instruction.encode_load_nil(dest)

          brk_scope = BreakScope.new(dest, @unwind_stack.size)
          @break_scopes.push(brk_scope)

          l_st = instructions.size
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, sz_r)
          j_ex = instructions.size
          instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

          seq_b = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_b, keys_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_b + 1).to_u8, i_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(k_r, seq_b, NativeId::ArrayGet))
          instructions << Instruction.encode_abc(Opcode::Move, seq_b, h_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_b + 1).to_u8, k_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(v_r, seq_b, NativeId::HashGet))
          allocator.free_temp(seq_b)
          allocator.free_temp((seq_b + 1).to_u8)

          if block.args.size >= 2
            bind_block_arg(block, 0, k_r, k_type, allocator, instructions, fn)
            bind_block_arg(block, 1, v_r, v_type, allocator, instructions, fn)
          elsif block.args.size == 1
            tup_r = allocator.alloc_temp
            cap_r = allocator.alloc_temp
            instructions << Instruction.encode_load_int(cap_r, 2_u16)
            instructions << Instruction.new(Instruction.call_native_raw(tup_r, cap_r, NativeId::ArrayNew))
            allocator.free_temp(cap_r)
            [k_r, v_r].each do |er|
              seq_p = allocator.alloc_contiguous(2)
              instructions << Instruction.encode_abc(Opcode::Move, seq_p, tup_r, 0_u8)
              instructions << Instruction.encode_abc(Opcode::Move, (seq_p + 1).to_u8, er, 0_u8)
              dummy = allocator.alloc_temp
              instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_p, NativeId::ArrayPush))
              allocator.free_temp(dummy)
              allocator.free_temp(seq_p)
              allocator.free_temp((seq_p + 1).to_u8)
            end
            bind_block_arg(block, 0, tup_r, "Tuple(#{k_type || "Object"}, #{v_type || "Object"})", allocator, instructions, fn)
            allocator.free_temp(tup_r)
          end

          b_res = compile_block_body(block.body, allocator, instructions, fn)
          allocator.free_temp(b_res)

          one_r = allocator.alloc_temp
          instructions << Instruction.encode_load_int(one_r, 1_u16)
          instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
          allocator.free_temp(one_r)

          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
          instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_ex - 1).to_i16)
          @break_scopes.pop
          end_p = instructions.size
          brk_scope.jumps.each { |bj| instructions[bj] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - bj - 1).to_i16) }
          [h_reg, keys_reg, sz_r, i_r, cond_r, k_r, v_r].each { |r| allocator.free_temp(r) }
          return dest
        end

        # Slice#each
        if recv_type.try(&.starts_with?("Slice")) == true
          get_op = pointer_get_op(recv_type)
          elem_t = unwrap_element_type(recv_type)
          s_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          ptr_r = allocator.alloc_temp
          sz_r = allocator.alloc_temp
          seq_g = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_g, s_reg, 0_u8)
          instructions << Instruction.encode_load_int((seq_g + 1).to_u8, 0_u16)
          instructions << Instruction.new(Instruction.call_native_raw(ptr_r, seq_g, NativeId::ObjectGetField))
          instructions << Instruction.encode_abc(Opcode::Move, seq_g, s_reg, 0_u8)
          instructions << Instruction.encode_load_int((seq_g + 1).to_u8, 1_u16)
          instructions << Instruction.new(Instruction.call_native_raw(sz_r, seq_g, NativeId::ObjectGetField))
          allocator.free_temp(seq_g)
          allocator.free_temp((seq_g + 1).to_u8)

          i_r = allocator.alloc_temp
          cond_r = allocator.alloc_temp
          el_r = allocator.alloc_temp
          instructions << Instruction.encode_load_int(i_r, 0_u16)
          instructions << Instruction.encode_load_nil(dest)

          brk_scope = BreakScope.new(dest, @unwind_stack.size)
          @break_scopes.push(brk_scope)

          l_st = instructions.size
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_r, i_r, sz_r)
          j_ex = instructions.size
          instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

          seq_p = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_p, ptr_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_p + 1).to_u8, i_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(el_r, seq_p, get_op))
          allocator.free_temp(seq_p)
          allocator.free_temp((seq_p + 1).to_u8)

          bind_block_arg(block, 0, el_r, elem_t, allocator, instructions, fn)
          b_res = compile_block_body(block.body, allocator, instructions, fn)
          allocator.free_temp(b_res)

          one_r = allocator.alloc_temp
          instructions << Instruction.encode_load_int(one_r, 1_u16)
          instructions << Instruction.encode_abc(Opcode::Add, i_r, i_r, one_r)
          allocator.free_temp(one_r)

          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
          instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_ex - 1).to_i16)
          @break_scopes.pop
          end_p = instructions.size
          brk_scope.jumps.each { |bj| instructions[bj] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - bj - 1).to_i16) }
          [s_reg, ptr_r, sz_r, i_r, cond_r, el_r].each { |r| allocator.free_temp(r) }
          return dest
        end

        # Array#each
        elem_t = unwrap_element_type(recv_type)
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        size_reg = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(size_reg, arr_reg, NativeId::ArraySize))
        iter_reg = allocator.alloc_temp
        item_reg = allocator.alloc_temp
        cond_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(iter_reg, 0_u16)
        instructions << Instruction.encode_load_nil(dest)

        brk_scope = BreakScope.new(dest, @unwind_stack.size)
        @break_scopes.push(brk_scope)

        loop_start = instructions.size
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_reg, iter_reg, size_reg)
        exit_jump_idx = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_reg, 0_i16)

        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, iter_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(item_reg, seq_base, NativeId::ArrayGet))
        allocator.free_temp(seq_base)
        allocator.free_temp((seq_base + 1).to_u8)

        bind_block_arg(block, 0, item_reg, elem_t, allocator, instructions, fn)
        b_res = compile_block_body(block.body, allocator, instructions, fn)
        allocator.free_temp(b_res)

        one_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(one_reg, 1_u16)
        instructions << Instruction.encode_abc(Opcode::Add, iter_reg, iter_reg, one_reg)
        allocator.free_temp(one_reg)

        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (loop_start - instructions.size - 1).to_i16)
        instructions[exit_jump_idx] = Instruction.encode_jump_if_false(cond_reg, (instructions.size - exit_jump_idx - 1).to_i16)
        @break_scopes.pop
        end_p = instructions.size
        brk_scope.jumps.each { |bj| instructions[bj] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - bj - 1).to_i16) }
        [arr_reg, size_reg, iter_reg, item_reg, cond_reg].each { |r| allocator.free_temp(r) }
        return dest
      end

      if (node.name == "each_index" || node.name == "each_with_index") && node.obj && (block = node.block)
        elem_t = unwrap_element_type(recv_type)
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        size_reg = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(size_reg, arr_reg, NativeId::ArraySize))
        iter_reg = allocator.alloc_temp
        item_reg = allocator.alloc_temp
        cond_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(iter_reg, 0_u16)
        instructions << Instruction.encode_load_nil(dest)

        brk_scope = BreakScope.new(dest, @unwind_stack.size)
        @break_scopes.push(brk_scope)

        loop_start = instructions.size
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_reg, iter_reg, size_reg)
        exit_jump_idx = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_reg, 0_i16)

        if node.name == "each_index"
          bind_block_arg(block, 0, iter_reg, "Int32", allocator, instructions, fn)
        else
          seq_base = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, arr_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, iter_reg, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(item_reg, seq_base, NativeId::ArrayGet))
          allocator.free_temp(seq_base)
          allocator.free_temp((seq_base + 1).to_u8)
          bind_block_arg(block, 0, item_reg, elem_t, allocator, instructions, fn)
          bind_block_arg(block, 1, iter_reg, "Int32", allocator, instructions, fn)
        end

        b_res = compile_block_body(block.body, allocator, instructions, fn)
        allocator.free_temp(b_res)

        one_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(one_reg, 1_u16)
        instructions << Instruction.encode_abc(Opcode::Add, iter_reg, iter_reg, one_reg)
        allocator.free_temp(one_reg)

        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (loop_start - instructions.size - 1).to_i16)
        instructions[exit_jump_idx] = Instruction.encode_jump_if_false(cond_reg, (instructions.size - exit_jump_idx - 1).to_i16)
        @break_scopes.pop
        end_p = instructions.size
        brk_scope.jumps.each { |bj| instructions[bj] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - bj - 1).to_i16) }
        [arr_reg, size_reg, iter_reg, item_reg, cond_reg].each { |r| allocator.free_temp(r) }
        return dest
      end

      if ["map", "select", "find_all", "reject"].includes?(node.name) && node.obj && (block = node.block)
        elem_t = unwrap_element_type(recv_type)
        arr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        size_reg = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(size_reg, arr_reg, NativeId::ArraySize))

        res_arr = allocator.alloc_temp
        cap_reg = allocator.alloc_temp
        instructions << Instruction.encode_abc(Opcode::Move, cap_reg, size_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(res_arr, cap_reg, NativeId::ArrayNew))
        allocator.free_temp(cap_reg)
        instructions << Instruction.encode_abc(Opcode::Move, dest, res_arr, 0_u8)

        iter_reg = allocator.alloc_temp
        item_reg = allocator.alloc_temp
        cond_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(iter_reg, 0_u16)

        brk_scope = BreakScope.new(dest, @unwind_stack.size)
        @break_scopes.push(brk_scope)

        loop_start = instructions.size
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_reg, iter_reg, size_reg)
        exit_jump_idx = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_reg, 0_i16)

        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, arr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, iter_reg, 0_u8)
        instructions << Instruction.new(Instruction.call_native_raw(item_reg, seq_base, NativeId::ArrayGet))
        allocator.free_temp(seq_base)
        allocator.free_temp((seq_base + 1).to_u8)

        bind_block_arg(block, 0, item_reg, elem_t, allocator, instructions, fn)
        b_val = compile_block_body(block.body, allocator, instructions, fn)

        if node.name == "map"
          push_base = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, push_base, res_arr, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (push_base + 1).to_u8, b_val, 0_u8)
          dummy_dest = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(dummy_dest, push_base, NativeId::ArrayPush))
          allocator.free_temp(push_base)
          allocator.free_temp((push_base + 1).to_u8)
          allocator.free_temp(dummy_dest)
        else
          skip_push_idx = instructions.size
          if node.name == "reject"
            instructions << Instruction.encode_jump_if_true(b_val, 0_i16)
          else
            instructions << Instruction.encode_jump_if_false(b_val, 0_i16)
          end
          push_base = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, push_base, res_arr, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (push_base + 1).to_u8, item_reg, 0_u8)
          dummy_dest = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(dummy_dest, push_base, NativeId::ArrayPush))
          allocator.free_temp(push_base)
          allocator.free_temp((push_base + 1).to_u8)
          allocator.free_temp(dummy_dest)
          off_sk = (instructions.size - skip_push_idx - 1).to_i16
          instructions[skip_push_idx] = node.name == "reject" ? Instruction.encode_jump_if_true(b_val, off_sk) : Instruction.encode_jump_if_false(b_val, off_sk)
        end
        allocator.free_temp(b_val)

        one_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(one_reg, 1_u16)
        instructions << Instruction.encode_abc(Opcode::Add, iter_reg, iter_reg, one_reg)
        allocator.free_temp(one_reg)

        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (loop_start - instructions.size - 1).to_i16)
        instructions[exit_jump_idx] = Instruction.encode_jump_if_false(cond_reg, (instructions.size - exit_jump_idx - 1).to_i16)
        @break_scopes.pop
        end_p = instructions.size
        brk_scope.jumps.each { |bj| instructions[bj] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - bj - 1).to_i16) }

        [arr_reg, size_reg, res_arr, iter_reg, item_reg, cond_reg].each { |r| allocator.free_temp(r) }
        return dest
      end

      nil
    end
  end
end
