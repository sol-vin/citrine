require "compiler/crystal/syntax"
require "./types"
require "../opcode"
require "../register_alloc"

module Citrine
  class BytecodeCompiler
    private def compile_concurrency_call(
      node : Crystal::Call,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
      dest : UInt8,
      obj_str : String,
    ) : UInt8?
      # Concurrency: yield
      if node.name == "yield" && (obj_str.empty? || obj_str == "Citrine" || obj_str == "Fiber")
        instructions << Instruction.encode_yield
        return dest
      end

      # Concurrency: Channel.new(cap) / Channel(T).new(cap) — never hijack user classes whose names contain "Channel"!
      is_builtin_channel_ctor =
        (node.name == "channel_new") ||
          (node.name == "new" && !@classes.has_key?(obj_str) &&
            (obj_str == "Channel" || obj_str.starts_with?("Channel(") ||
              obj_str == "Citrine::Channel" || obj_str.starts_with?("Citrine::Channel(")))
      if is_builtin_channel_ctor
        cap_reg = if node.args.size > 0
                    compile_node(node.args[0], allocator, instructions, fn)
                  else
                    r = allocator.alloc_temp
                    instructions << Instruction.encode_load_int(r, 32_u16)
                    r
                  end
        instr_val = Instruction.call_native_raw(dest, cap_reg, NativeId::ChannelNew)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(cap_reg)
        return dest
      end

      # Concurrency: ch.send(val)
      if node.name == "send" && node.obj && node.args.size == 1 && !user_type_defines_method?(node.obj, "send")
        ch_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        val_reg = compile_node(node.args[0], allocator, instructions, fn)
        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, ch_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, val_reg, 0_u8)
        instr_val = Instruction.call_native_raw(dest, seq_base, NativeId::ChannelSend)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(ch_reg)
        allocator.free_temp(val_reg)
        allocator.free_temp(seq_base)
        allocator.free_temp((seq_base + 1).to_u8)
        return dest
      end

      # Concurrency: ch.receive
      if node.name == "receive" && node.obj && !user_type_defines_method?(node.obj, "receive")
        ch_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        instr_val = Instruction.call_native_raw(dest, ch_reg, NativeId::ChannelReceive)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(ch_reg)
        return dest
      end

      recv_conc_type = infer_expr_type(node.obj)
      is_chan = recv_conc_type.try { |t| t.starts_with?("Channel") || t.starts_with?("Citrine::Channel") } == true

      # Concurrency: ch.try_receive
      if node.name == "try_receive" && node.obj
        ch_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        if is_chan && unwrap_element_type(recv_conc_type) == "Int32"
          cnt_r = allocator.alloc_temp
          zero_r = allocator.alloc_temp
          has_r = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(cnt_r, ch_reg, NativeId::ChannelCount))
          instructions << Instruction.encode_load_int(zero_r, 0_u16)
          instructions << Instruction.encode_cmp(CompareSubOp::Gt, has_r, cnt_r, zero_r)
          j_non_empty = instructions.size
          instructions << Instruction.encode_jump_if_true(has_r, 0_i16)
          instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, dest, 0x8000_u16)
          j_tr_done = instructions.size
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
          instructions[j_non_empty] = Instruction.encode_jump_if_true(has_r, (instructions.size - j_non_empty - 1).to_i16)
          instructions << Instruction.new(Instruction.call_native_raw(dest, ch_reg, NativeId::ChannelTryReceive))
          instructions[j_tr_done] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - j_tr_done - 1).to_i16)
          [cnt_r, zero_r, has_r].each { |r| allocator.free_temp(r) }
        else
          instr_val = Instruction.call_native_raw(dest, ch_reg, NativeId::ChannelTryReceive)
          instructions << Instruction.new(instr_val)
        end
        allocator.free_temp(ch_reg)
        return dest
      end

      # Concurrency: ch.size / ch.count
      if is_chan && node.obj && (node.name == "size" || node.name == "count") && node.args.empty?
        ch_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        instr_val = Instruction.call_native_raw(dest, ch_reg, NativeId::ChannelCount)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(ch_reg)
        return dest
      end

      # Concurrency: ch.capacity
      if is_chan && node.name == "capacity" && node.obj && node.args.empty?
        ch_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        instr_val = Instruction.call_native_raw(dest, ch_reg, NativeId::ChannelCapacity)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(ch_reg)
        return dest
      end

      nil
    end

    private def compile_spawn(
      node : Crystal::Call,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      dest = allocator.alloc_temp
      block = node.block
      unless block
        instructions << Instruction.encode_load_nil(dest)
        return dest
      end

      captured_vars = [] of String
      collect_free_vars(block.body, allocator, Set(String).new, captured_vars)
      captures_self = @current_self_reg != nil && uses_self_or_ivar?(block.body)

      all_arg_names = block.args.map(&.name)
      all_arg_names << "__fiber_self" if captures_self
      all_arg_names.concat(captured_vars)

      fiber_fn_name = "__fiber_#{@functions.size}"
      fiber_fn = CompiledFunction.new(fiber_fn_name, all_arg_names.size.to_u8)
      fiber_allocator = RegisterAllocator.new(all_arg_names)
      fiber_instructions = [] of Instruction

      all_arg_names.each_with_index do |name, idx|
        @source_map.record_register(fiber_fn_name, idx, name)
      end

      # Compile fiber body in isolated control-flow & exception scope
      saved_breaks = @break_scopes
      saved_nexts = @next_scopes
      saved_inl_rets = @inline_return_scopes
      saved_yields = @yield_contexts
      saved_unwinds = @unwind_stack
      saved_boxed = @boxed_vars
      saved_alloc_boxes = @allocated_boxes
      saved_var_types = @var_types.dup
      saved_self_reg = @current_self_reg

      outer_boxed_caps = captured_vars.select { |cv| saved_boxed.includes?(cv) }
      fib_boxed = Set(String).new(outer_boxed_caps)
      fib_cands = Set(String).new(all_arg_names)
      scan_boxed_locals(block.body, fib_cands, fib_boxed)

      @break_scopes = [] of BreakScope
      @next_scopes = [] of NextScope
      @inline_return_scopes = [] of BreakScope
      @yield_contexts = [] of YieldContext
      @unwind_stack = [] of UnwindEntry
      @boxed_vars = fib_boxed
      @allocated_boxes = Set(String).new(outer_boxed_caps)
      @current_self_reg = captures_self ? fiber_allocator.get_local("__fiber_self") : nil

      ret_reg = compile_block_body(block.body, fiber_allocator, fiber_instructions, fiber_fn)
      fiber_instructions << Instruction.encode_abc(Opcode::Return, ret_reg, 0_u8, 0_u8)

      @break_scopes = saved_breaks
      @next_scopes = saved_nexts
      @inline_return_scopes = saved_inl_rets
      @yield_contexts = saved_yields
      @unwind_stack = saved_unwinds
      @boxed_vars = saved_boxed
      @allocated_boxes = saved_alloc_boxes
      @var_types = saved_var_types
      @current_self_reg = saved_self_reg

      fiber_fn.num_registers = fiber_allocator.max_registers
      fiber_fn.instructions = fiber_instructions

      func_idx = register_compiled_function(fiber_fn)

      # Allocate contiguous high-register call frame so spawn arguments never clobber live locals!
      total_spawn_args = node.args.size + (captures_self ? 1 : 0) + captured_vars.size
      spawn_base = allocator.alloc_call_frame(total_spawn_args + 1)
      arg_offset = 0
      node.args.each do |arg|
        reg = compile_node(arg, allocator, instructions, fn)
        target_reg = (spawn_base + 1_u8 + arg_offset.to_u8).to_u8
        instructions << Instruction.encode_abc(Opcode::Move, target_reg, reg, 0_u8)
        allocator.free_temp(reg)
        arg_offset += 1
      end

      # Pass captured outer `self` when spawned inside an instance method
      if captures_self && (sreg = @current_self_reg)
        target_reg = (spawn_base + 1_u8 + arg_offset.to_u8).to_u8
        instructions << Instruction.encode_abc(Opcode::Move, target_reg, sreg, 0_u8)
        arg_offset += 1
      end

      # Pass captured outer variables
      captured_vars.each do |cvar|
        if outer_reg = allocator.get_local(cvar)
          target_reg = (spawn_base + 1_u8 + arg_offset.to_u8).to_u8
          instructions << Instruction.encode_abc(Opcode::Move, target_reg, outer_reg, 0_u8)
          arg_offset += 1
        end
      end

      instructions << Instruction.encode_spawn_fiber(spawn_base, func_idx.to_u16)
      instructions << Instruction.encode_abc(Opcode::Move, dest, spawn_base, 0_u8)
      (total_spawn_args + 1).times { |i| allocator.free_temp((spawn_base + i).to_u8) }
      dest
    end

    # Compiles multi-channel CSP `select ... when x = ch.receive / when ch.send(v) ... [else ...] end`
    private def compile_select(
      node : Crystal::Select,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      dest = allocator.alloc_temp
      instructions << Instruction.encode_load_nil(dest)
      has_else = node.else != nil && !node.else.is_a?(Crystal::Nop)

      spin_reg : UInt8? = nil
      loop_start = instructions.size
      unless has_else
        sr = allocator.alloc_temp
        instructions << Instruction.encode_load_int(sr, 512_u16)
        spin_reg = sr
        loop_start = instructions.size
      end

      end_jumps = [] of Int32
      zero_reg = allocator.alloc_temp
      instructions << Instruction.encode_load_int(zero_reg, 0_u16)

      node.whens.each do |w|
        cond = w.conds.first?
        next unless cond

        assign_var : Crystal::ASTNode? = nil
        call_node : Crystal::Call? = nil
        if cond.is_a?(Crystal::Assign) && cond.value.is_a?(Crystal::Call)
          assign_var = cond.target
          call_node = cond.value.as(Crystal::Call)
        elsif cond.is_a?(Crystal::Call)
          call_node = cond
        end

        unless call_node && call_node.obj
          compile_error("select 'when' clause must be a Channel#receive or Channel#send operation", cond)
        end

        ch_expr = call_node.obj.not_nil!
        ch_reg = compile_node(ch_expr, allocator, instructions, fn)

        if call_node.name == "receive" || call_node.name == "receive?"
          cnt_r = emit_native_call(NativeId::ChannelCount, [ch_reg], allocator, instructions)
          ready_r = allocator.alloc_temp
          instructions << Instruction.encode_cmp(CompareSubOp::Gt, ready_r, cnt_r, zero_reg)
          allocator.free_temp(cnt_r)

          j_skip = instructions.size
          instructions << Instruction.encode_jump_if_false(ready_r, 0_i16)
          allocator.free_temp(ready_r)

          val_r = emit_native_call(NativeId::ChannelReceive, [ch_reg], allocator, instructions)
          if tgt = assign_var
            val_t = unwrap_element_type(infer_expr_type(ch_expr))
            assign_target_value(tgt, val_r, val_t, allocator, instructions, fn)
          end
          allocator.free_temp(val_r)
          allocator.free_temp(ch_reg)

          b_reg = compile_node(w.body, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, b_reg, 0_u8)
          allocator.free_temp(b_reg)

          end_jumps << instructions.size
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
          instructions[j_skip] = Instruction.encode_jump_if_false(ready_r, (instructions.size - j_skip - 1).to_i16)
        elsif call_node.name == "send" && call_node.args.size == 1
          cnt_r = emit_native_call(NativeId::ChannelCount, [ch_reg], allocator, instructions)
          cap_r = emit_native_call(NativeId::ChannelCapacity, [ch_reg], allocator, instructions)
          ready_r = allocator.alloc_temp
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, ready_r, cnt_r, cap_r)
          allocator.free_temp(cnt_r)
          allocator.free_temp(cap_r)

          j_skip = instructions.size
          instructions << Instruction.encode_jump_if_false(ready_r, 0_i16)
          allocator.free_temp(ready_r)

          send_val = compile_node(call_node.args[0], allocator, instructions, fn)
          dummy_s = emit_native_call(NativeId::ChannelSend, [ch_reg, send_val], allocator, instructions)
          allocator.free_temp(send_val)
          allocator.free_temp(dummy_s)
          allocator.free_temp(ch_reg)

          b_reg = compile_node(w.body, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, b_reg, 0_u8)
          allocator.free_temp(b_reg)

          end_jumps << instructions.size
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
          instructions[j_skip] = Instruction.encode_jump_if_false(ready_r, (instructions.size - j_skip - 1).to_i16)
        else
          compile_error("Unsupported select operation '#{call_node.name}'", call_node)
        end
      end

      if has_else && (el_node = node.else)
        el_r = compile_node(el_node, allocator, instructions, fn)
        instructions << Instruction.encode_abc(Opcode::Move, dest, el_r, 0_u8)
        allocator.free_temp(el_r)
      elsif sr = spin_reg
        instructions << Instruction.encode_yield
        one_r = allocator.alloc_temp
        instructions << Instruction.encode_load_int(one_r, 1_u16)
        instructions << Instruction.encode_abc(Opcode::Sub, sr, sr, one_r)
        allocator.free_temp(one_r)
        cond_spin = allocator.alloc_temp
        instructions << Instruction.encode_cmp(CompareSubOp::Gt, cond_spin, sr, zero_reg)
        instructions << Instruction.encode_jump_if_true(cond_spin, (loop_start - instructions.size - 1).to_i16)
        allocator.free_temp(cond_spin)
        allocator.free_temp(sr)
      end

      allocator.free_temp(zero_reg)
      end_pos = instructions.size
      end_jumps.each do |ej|
        instructions[ej] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - ej - 1).to_i16)
      end
      dest
    end
  end
end
