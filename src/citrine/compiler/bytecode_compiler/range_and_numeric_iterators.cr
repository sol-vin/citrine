require "compiler/crystal/syntax"
require "./types"
require "../opcode"
require "../register_alloc"

module Citrine
  class BytecodeCompiler
    private def is_range_expr?(node : Crystal::ASTNode?) : Bool
      return false unless node
      return true if node.is_a?(Crystal::RangeLiteral)
      if node.is_a?(Crystal::Expressions) && node.expressions.size == 1 && node.expressions.first.is_a?(Crystal::RangeLiteral)
        return true
      end
      infer_expr_type(node).try(&.starts_with?("Range")) == true
    end

    # Extracts {from_reg, to_reg, excl_reg_or_nil, static_excl_bool} for any literal or variable Range.
    private def compile_range_bounds(
      node : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : Tuple(UInt8, UInt8, UInt8?, Bool)
      lit = if node.is_a?(Crystal::RangeLiteral)
              node
            elsif node.is_a?(Crystal::Expressions) && node.expressions.size == 1 && node.expressions.first.is_a?(Crystal::RangeLiteral)
              node.expressions.first.as(Crystal::RangeLiteral)
            else
              nil
            end
      if lit
        from_reg = compile_node(lit.from, allocator, instructions, fn)
        to_reg = compile_node(lit.to, allocator, instructions, fn)
        {from_reg, to_reg, nil, lit.exclusive?}
      else
        r_reg = compile_node(node, allocator, instructions, fn)
        from_reg = allocator.alloc_temp
        to_reg = allocator.alloc_temp
        excl_reg = allocator.alloc_temp
        seq_base = allocator.alloc_contiguous(2)

        instructions << Instruction.encode_abc(Opcode::Move, seq_base, r_reg, 0_u8)
        instructions << Instruction.encode_load_int((seq_base + 1).to_u8, 0_u16)
        instructions << Instruction.new(Instruction.call_native_raw(from_reg, seq_base, NativeId::ArrayGet))

        instructions << Instruction.encode_abc(Opcode::Move, seq_base, r_reg, 0_u8)
        instructions << Instruction.encode_load_int((seq_base + 1).to_u8, 1_u16)
        instructions << Instruction.new(Instruction.call_native_raw(to_reg, seq_base, NativeId::ArrayGet))

        instructions << Instruction.encode_abc(Opcode::Move, seq_base, r_reg, 0_u8)
        instructions << Instruction.encode_load_int((seq_base + 1).to_u8, 2_u16)
        instructions << Instruction.new(Instruction.call_native_raw(excl_reg, seq_base, NativeId::ArrayGet))

        allocator.free_temp(seq_base)
        allocator.free_temp((seq_base + 1).to_u8)
        allocator.free_temp(r_reg)
        {from_reg, to_reg, excl_reg, false}
      end
    end

    private def emit_range_cond(
      cond_reg : UInt8,
      val_reg : UInt8,
      to_reg : UInt8,
      excl_reg : UInt8?,
      static_excl : Bool,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
    )
      if excl_r = excl_reg
        j_excl = instructions.size
        instructions << Instruction.encode_jump_if_true(excl_r, 0_i16)
        instructions << Instruction.encode_cmp(CompareSubOp::Le, cond_reg, val_reg, to_reg)
        j_done = instructions.size
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
        instructions[j_excl] = Instruction.encode_jump_if_true(excl_r, (instructions.size - j_excl - 1).to_i16)
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_reg, val_reg, to_reg)
        instructions[j_done] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - j_done - 1).to_i16)
      elsif static_excl
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_reg, val_reg, to_reg)
      else
        instructions << Instruction.encode_cmp(CompareSubOp::Le, cond_reg, val_reg, to_reg)
      end
    end

    # Desugars `&proc` block forwarding (`arr.map(&fn)`, `5.times(&cb)`) into an inline block call.
    private def normalize_collection_block_arg(
      node : Crystal::Call,
      recv_type : String?,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : Crystal::Call
      if node.block.nil? && (ba = node.block_arg)
        proc_var : Crystal::Var = if ba.is_a?(Crystal::Var)
          ba
        else
          @inline_counter += 1
          tmp_p = "__bproc_#{@inline_counter}"
          p_reg = compile_node(ba, allocator, instructions, fn)
          loc_p = allocator.allocate_local(tmp_p)
          instructions << Instruction.encode_abc(Opcode::Move, loc_p, p_reg, 0_u8)
          allocator.free_temp(p_reg)
          @var_types[tmp_p] = infer_expr_type(ba) || "Proc"
          Crystal::Var.new(tmp_p)
        end
        two_arg = node.name == "each_with_index" || node.name == "sort!" ||
                  (node.name == "each" && recv_type.try(&.starts_with?("Hash")) == true)
        b_vars = two_arg ? [Crystal::Var.new("__ba0"), Crystal::Var.new("__ba1")] : [Crystal::Var.new("__ba0")]
        c_args = b_vars.map { |v| Crystal::Var.new(v.name).as(Crystal::ASTNode) }
        synth_blk = Crystal::Block.new(b_vars, Crystal::Call.new(Crystal::Var.new(proc_var.name), "call", c_args))
        node = Crystal::Call.new(node.obj, node.name, node.args, block: synth_blk, named_args: node.named_args, global: node.global?)
      end
      node
    end

    private def compile_numeric_or_range_iterator(
      node : Crystal::Call,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
      dest : UInt8,
    ) : UInt8?
      # --- 1. Numeric Iterators: times, upto, downto ---
      if node.name == "times" && node.obj && node.args.empty? && (block = node.block)
        count_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        iter_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(iter_reg, 0_u16)
        instructions << Instruction.encode_load_nil(dest)

        brk_scope = BreakScope.new(dest, @unwind_stack.size)
        @break_scopes.push(brk_scope)

        loop_start = instructions.size
        cond_reg = allocator.alloc_temp
        instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_reg, iter_reg, count_reg)
        exit_jump_idx = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_reg, 0_i16)

        bind_block_arg(block, 0, iter_reg, "Int32", allocator, instructions, fn)
        b_res = compile_block_body(block.body, allocator, instructions, fn)
        allocator.free_temp(b_res)

        one_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(one_reg, 1_u16)
        instructions << Instruction.encode_abc(Opcode::Add, iter_reg, iter_reg, one_reg)
        allocator.free_temp(one_reg)

        back_offset = (loop_start - instructions.size - 1).to_i16
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, back_offset)

        instructions[exit_jump_idx] = Instruction.encode_jump_if_false(cond_reg, (instructions.size - exit_jump_idx - 1).to_i16)
        @break_scopes.pop
        end_pos = instructions.size
        brk_scope.jumps.each do |j_idx|
          instructions[j_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - j_idx - 1).to_i16)
        end

        allocator.free_temp(count_reg)
        allocator.free_temp(iter_reg)
        allocator.free_temp(cond_reg)
        return dest
      end

      if (node.name == "upto" || node.name == "downto") && node.obj && node.args.size == 1 && (block = node.block)
        from_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        to_reg = compile_node(node.args[0], allocator, instructions, fn)
        iter_reg = allocator.alloc_temp
        instructions << Instruction.encode_abc(Opcode::Move, iter_reg, from_reg, 0_u8)
        instructions << Instruction.encode_load_nil(dest)

        brk_scope = BreakScope.new(dest, @unwind_stack.size)
        @break_scopes.push(brk_scope)

        loop_start = instructions.size
        cond_reg = allocator.alloc_temp
        cmp_op = node.name == "upto" ? CompareSubOp::Le : CompareSubOp::Ge
        instructions << Instruction.encode_cmp(cmp_op, cond_reg, iter_reg, to_reg)
        exit_jump_idx = instructions.size
        instructions << Instruction.encode_jump_if_false(cond_reg, 0_i16)

        bind_block_arg(block, 0, iter_reg, "Int32", allocator, instructions, fn)
        b_res = compile_block_body(block.body, allocator, instructions, fn)
        allocator.free_temp(b_res)

        one_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(one_reg, 1_u16)
        step_op = node.name == "upto" ? Opcode::Add : Opcode::Sub
        instructions << Instruction.encode_abc(step_op, iter_reg, iter_reg, one_reg)
        allocator.free_temp(one_reg)

        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (loop_start - instructions.size - 1).to_i16)
        instructions[exit_jump_idx] = Instruction.encode_jump_if_false(cond_reg, (instructions.size - exit_jump_idx - 1).to_i16)
        @break_scopes.pop
        end_pos = instructions.size
        brk_scope.jumps.each do |j_idx|
          instructions[j_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - j_idx - 1).to_i16)
        end

        allocator.free_temp(from_reg)
        allocator.free_temp(to_reg)
        allocator.free_temp(iter_reg)
        allocator.free_temp(cond_reg)
        return dest
      end

      # --- 6. Range Methods (literal or Range variable!) ---
      if node.obj && is_range_expr?(node.obj)
        r_obj = node.obj.not_nil!
        case node.name
        when "begin"
          if node.args.empty?
            from_r, to_r, excl_r, _ = compile_range_bounds(r_obj, allocator, instructions, fn)
            instructions << Instruction.encode_abc(Opcode::Move, dest, from_r, 0_u8)
            [from_r, to_r].each { |r| allocator.free_temp(r) }
            allocator.free_temp(excl_r) if excl_r
            return dest
          end
        when "end"
          if node.args.empty?
            from_r, to_r, excl_r, _ = compile_range_bounds(r_obj, allocator, instructions, fn)
            instructions << Instruction.encode_abc(Opcode::Move, dest, to_r, 0_u8)
            [from_r, to_r].each { |r| allocator.free_temp(r) }
            allocator.free_temp(excl_r) if excl_r
            return dest
          end
        when "excludes_end?"
          if node.args.empty?
            from_r, to_r, excl_r, static_excl = compile_range_bounds(r_obj, allocator, instructions, fn)
            if excl_r
              instructions << Instruction.encode_abc(Opcode::Move, dest, excl_r, 0_u8)
              allocator.free_temp(excl_r)
            else
              instructions << Instruction.encode_load_bool(dest, static_excl)
            end
            allocator.free_temp(from_r)
            allocator.free_temp(to_r)
            return dest
          end
        when "includes?"
          if node.args.size == 1
            from_r, to_r, excl_r, static_excl = compile_range_bounds(r_obj, allocator, instructions, fn)
            val_r = compile_node(node.args[0], allocator, instructions, fn)
            ge_r = allocator.alloc_temp
            le_r = allocator.alloc_temp
            instructions << Instruction.encode_cmp(CompareSubOp::Ge, ge_r, val_r, from_r)
            emit_range_cond(le_r, val_r, to_r, excl_r, static_excl, allocator, instructions)
            instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, dest, ge_r, le_r)
            [from_r, to_r, val_r, ge_r, le_r].each { |r| allocator.free_temp(r) }
            allocator.free_temp(excl_r) if excl_r
            return dest
          end
        when "size"
          if node.args.empty?
            from_r, to_r, excl_r, static_excl = compile_range_bounds(r_obj, allocator, instructions, fn)
            instructions << Instruction.encode_abc(Opcode::Sub, dest, to_r, from_r)
            if excl_r
              j_ex = instructions.size
              instructions << Instruction.encode_jump_if_true(excl_r, 0_i16)
              one_r = allocator.alloc_temp
              instructions << Instruction.encode_load_int(one_r, 1_u16)
              instructions << Instruction.encode_abc(Opcode::Add, dest, dest, one_r)
              allocator.free_temp(one_r)
              instructions[j_ex] = Instruction.encode_jump_if_true(excl_r, (instructions.size - j_ex - 1).to_i16)
              allocator.free_temp(excl_r)
            elsif !static_excl
              one_r = allocator.alloc_temp
              instructions << Instruction.encode_load_int(one_r, 1_u16)
              instructions << Instruction.encode_abc(Opcode::Add, dest, dest, one_r)
              allocator.free_temp(one_r)
            end
            zero_r = allocator.alloc_temp
            cmp_r = allocator.alloc_temp
            instructions << Instruction.encode_load_int(zero_r, 0_u16)
            instructions << Instruction.encode_cmp(CompareSubOp::Lt, cmp_r, dest, zero_r)
            j_ok = instructions.size
            instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
            instructions << Instruction.encode_load_int(dest, 0_u16)
            instructions[j_ok] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - j_ok - 1).to_i16)
            [from_r, to_r, zero_r, cmp_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "to_a"
          if node.args.empty?
            from_r, to_r, excl_r, static_excl = compile_range_bounds(r_obj, allocator, instructions, fn)
            cap_r = allocator.alloc_temp
            instructions << Instruction.encode_load_int(cap_r, 8_u16)
            instructions << Instruction.new(Instruction.call_native_raw(dest, cap_r, NativeId::ArrayNew))
            allocator.free_temp(cap_r)
            iter_r = allocator.alloc_temp
            cond_r = allocator.alloc_temp
            one_r = allocator.alloc_temp
            instructions << Instruction.encode_abc(Opcode::Move, iter_r, from_r, 0_u8)
            instructions << Instruction.encode_load_int(one_r, 1_u16)
            l_st = instructions.size
            emit_range_cond(cond_r, iter_r, to_r, excl_r, static_excl, allocator, instructions)
            j_ex = instructions.size
            instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)
            seq_b = allocator.alloc_contiguous(2)
            instructions << Instruction.encode_abc(Opcode::Move, seq_b, dest, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_b + 1).to_u8, iter_r, 0_u8)
            dummy = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_b, NativeId::ArrayPush))
            allocator.free_temp(dummy)
            allocator.free_temp(seq_b)
            allocator.free_temp((seq_b + 1).to_u8)
            instructions << Instruction.encode_abc(Opcode::Add, iter_r, iter_r, one_r)
            instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
            instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_ex - 1).to_i16)
            [from_r, to_r, iter_r, cond_r, one_r].each { |r| allocator.free_temp(r) }
            allocator.free_temp(excl_r) if excl_r
            return dest
          end
        when "sum"
          if node.args.empty? && node.block.nil?
            from_r, to_r, excl_r, static_excl = compile_range_bounds(r_obj, allocator, instructions, fn)
            instructions << Instruction.encode_load_int(dest, 0_u16)
            iter_r = allocator.alloc_temp
            cond_r = allocator.alloc_temp
            one_r = allocator.alloc_temp
            instructions << Instruction.encode_abc(Opcode::Move, iter_r, from_r, 0_u8)
            instructions << Instruction.encode_load_int(one_r, 1_u16)
            l_st = instructions.size
            emit_range_cond(cond_r, iter_r, to_r, excl_r, static_excl, allocator, instructions)
            j_ex = instructions.size
            instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)
            instructions << Instruction.encode_abc(Opcode::Add, dest, dest, iter_r)
            instructions << Instruction.encode_abc(Opcode::Add, iter_r, iter_r, one_r)
            instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
            instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_ex - 1).to_i16)
            [from_r, to_r, iter_r, cond_r, one_r].each { |r| allocator.free_temp(r) }
            allocator.free_temp(excl_r) if excl_r
            return dest
          end
        when "each", "map", "select", "find_all", "reject"
          if block = node.block
            from_r, to_r, excl_r, static_excl = compile_range_bounds(r_obj, allocator, instructions, fn)
            is_each = node.name == "each"
            res_arr : UInt8? = nil
            if is_each
              instructions << Instruction.encode_load_nil(dest)
            else
              res_arr = allocator.alloc_temp
              cap_r = allocator.alloc_temp
              instructions << Instruction.encode_load_int(cap_r, 8_u16)
              instructions << Instruction.new(Instruction.call_native_raw(res_arr, cap_r, NativeId::ArrayNew))
              allocator.free_temp(cap_r)
              instructions << Instruction.encode_abc(Opcode::Move, dest, res_arr, 0_u8)
            end

            iter_r = allocator.alloc_temp
            cond_r = allocator.alloc_temp
            instructions << Instruction.encode_abc(Opcode::Move, iter_r, from_r, 0_u8)

            brk_scope = BreakScope.new(dest, @unwind_stack.size)
            @break_scopes.push(brk_scope)

            l_st = instructions.size
            emit_range_cond(cond_r, iter_r, to_r, excl_r, static_excl, allocator, instructions)
            j_ex = instructions.size
            instructions << Instruction.encode_jump_if_false(cond_r, 0_i16)

            bind_block_arg(block, 0, iter_r, "Int32", allocator, instructions, fn)
            b_val = compile_block_body(block.body, allocator, instructions, fn)

            if node.name == "map"
              seq_p = allocator.alloc_contiguous(2)
              instructions << Instruction.encode_abc(Opcode::Move, seq_p, res_arr.not_nil!, 0_u8)
              instructions << Instruction.encode_abc(Opcode::Move, (seq_p + 1).to_u8, b_val, 0_u8)
              dummy = allocator.alloc_temp
              instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_p, NativeId::ArrayPush))
              allocator.free_temp(dummy)
              allocator.free_temp(seq_p)
              allocator.free_temp((seq_p + 1).to_u8)
            elsif !is_each
              skip_j = instructions.size
              if node.name == "reject"
                instructions << Instruction.encode_jump_if_true(b_val, 0_i16)
              else
                instructions << Instruction.encode_jump_if_false(b_val, 0_i16)
              end
              seq_p = allocator.alloc_contiguous(2)
              instructions << Instruction.encode_abc(Opcode::Move, seq_p, res_arr.not_nil!, 0_u8)
              instructions << Instruction.encode_abc(Opcode::Move, (seq_p + 1).to_u8, iter_r, 0_u8)
              dummy = allocator.alloc_temp
              instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_p, NativeId::ArrayPush))
              allocator.free_temp(dummy)
              allocator.free_temp(seq_p)
              allocator.free_temp((seq_p + 1).to_u8)
              off_sk = (instructions.size - skip_j - 1).to_i16
              instructions[skip_j] = node.name == "reject" ? Instruction.encode_jump_if_true(b_val, off_sk) : Instruction.encode_jump_if_false(b_val, off_sk)
            end
            allocator.free_temp(b_val)

            one_r = allocator.alloc_temp
            instructions << Instruction.encode_load_int(one_r, 1_u16)
            instructions << Instruction.encode_abc(Opcode::Add, iter_r, iter_r, one_r)
            allocator.free_temp(one_r)

            instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (l_st - instructions.size - 1).to_i16)
            instructions[j_ex] = Instruction.encode_jump_if_false(cond_r, (instructions.size - j_ex - 1).to_i16)
            @break_scopes.pop
            end_p = instructions.size
            brk_scope.jumps.each do |j_idx|
              instructions[j_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_p - j_idx - 1).to_i16)
            end

            [from_r, to_r, iter_r, cond_r].each { |r| allocator.free_temp(r) }
            allocator.free_temp(excl_r) if excl_r
            allocator.free_temp(res_arr) if res_arr
            return dest
          end
        end
      end

      # --- 7. Core Array / Collection Operations ---
      nil
    end
  end
end
