require "compiler/crystal/syntax"
require "./types"
require "./native_call_helpers"
require "../opcode"
require "../register_alloc"

module Citrine
  class BytecodeCompiler
    # Emits unwind actions (`ExcPop` and any crossed `ensure` blocks) from `@unwind_stack.size` down to `target_depth`.
    private def emit_unwind_to_depth(
      target_depth : Int32,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    )
      return if @unwind_stack.size <= target_depth
      idx = @unwind_stack.size - 1
      saved_stack = @unwind_stack.dup
      while idx >= target_depth
        entry = saved_stack[idx]
        if entry.has_exc_frame
          pop_d = emit_native_call(NativeId::ExcPop, [] of UInt8, allocator, instructions)
          allocator.free_temp(pop_d)
        end
        if ens = entry.ensure_node
          @unwind_stack = saved_stack[0...idx]
          ens_r = compile_node(ens, allocator, instructions, fn)
          allocator.free_temp(ens_r)
        end
        idx -= 1
      end
      @unwind_stack = saved_stack
    end

    private def compile_exception_handler(
      node : Crystal::ExceptionHandler,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      has_rescues_or_else = (node.rescues.try(&.empty?) == false) || (node.else != nil && !node.else.is_a?(Crystal::Nop))
      if node.ensure && has_rescues_or_else
        inner = Crystal::ExceptionHandler.new(node.body, node.rescues, node.else, nil)
        outer = Crystal::ExceptionHandler.new(inner, nil, nil, node.ensure)
        compile_ensure_only(outer, allocator, instructions, fn)
      elsif node.ensure
        compile_ensure_only(node, allocator, instructions, fn)
      else
        compile_rescue_else(node, allocator, instructions, fn)
      end
    end

    private def compile_ensure_only(
      node : Crystal::ExceptionHandler,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      dest = allocator.alloc_temp
      instructions << Instruction.encode_load_nil(dest)
      ens_node = node.ensure.not_nil!

      push_pc = instructions.size
      instructions << Instruction.new(Instruction.call_native_raw(0_u8, 0_u8, NativeId::ExcPush))

      @unwind_stack.push(UnwindEntry.new(ens_node, true))
      body_r = compile_node(node.body, allocator, instructions, fn)
      instructions << Instruction.encode_abc(Opcode::Move, dest, body_r, 0_u8)
      allocator.free_temp(body_r)
      @unwind_stack.pop

      pop_d = emit_native_call(NativeId::ExcPop, [] of UInt8, allocator, instructions)
      allocator.free_temp(pop_d)

      ens_norm = compile_node(ens_node, allocator, instructions, fn)
      allocator.free_temp(ens_norm)

      j_end = instructions.size
      instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)

      landing_pc = instructions.size
      rel = (landing_pc - push_pc - 1).clamp(0, 65535)
      instructions[push_pc] = Instruction.new(Instruction.call_native_raw(((rel >> 8) & 0xFF).to_u8, (rel & 0xFF).to_u8, NativeId::ExcPush))

      saved_exc = emit_native_call(NativeId::ExcGetCurrent, [] of UInt8, allocator, instructions)
      ens_err = compile_node(ens_node.clone, allocator, instructions, fn)
      allocator.free_temp(ens_err)

      reraise_d = emit_native_call(NativeId::ExcRaise, [saved_exc], allocator, instructions)
      allocator.free_temp(saved_exc)
      allocator.free_temp(reraise_d)

      instructions[j_end] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - j_end - 1).to_i16)
      dest
    end

    private def compile_rescue_else(
      node : Crystal::ExceptionHandler,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      dest = allocator.alloc_temp
      instructions << Instruction.encode_load_nil(dest)

      push_pc = instructions.size
      instructions << Instruction.new(Instruction.call_native_raw(0_u8, 0_u8, NativeId::ExcPush))

      @unwind_stack.push(UnwindEntry.new(nil, true))
      body_r = compile_node(node.body, allocator, instructions, fn)
      instructions << Instruction.encode_abc(Opcode::Move, dest, body_r, 0_u8)
      allocator.free_temp(body_r)
      @unwind_stack.pop

      pop_d = emit_native_call(NativeId::ExcPop, [] of UInt8, allocator, instructions)
      allocator.free_temp(pop_d)

      if el_node = node.else
        unless el_node.is_a?(Crystal::Nop)
          el_r = compile_node(el_node, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, el_r, 0_u8)
          allocator.free_temp(el_r)
        end
      end

      exit_jumps = [] of Int32
      exit_jumps << instructions.size
      instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)

      landing_pc = instructions.size
      rel = (landing_pc - push_pc - 1).clamp(0, 65535)
      instructions[push_pc] = Instruction.new(Instruction.call_native_raw(((rel >> 8) & 0xFF).to_u8, (rel & 0xFF).to_u8, NativeId::ExcPush))

      exc_reg = emit_native_call(NativeId::ExcGetCurrent, [] of UInt8, allocator, instructions)

      caught_unconditional = false
      if rescues = node.rescues
        rescues.each do |resc|
          r_types = resc.types
          next_rescue_jumps = [] of Int32
          inferred_exc_type = "Exception"

          if r_types && !r_types.empty?
            inferred_exc_type = normalize_type_name(r_types.first.to_s)
            target_ids = [] of UInt32
            r_types.each do |rt_node|
              tname = normalize_type_name(rt_node.to_s)
              if tid = resolve_type_id(tname)
                matching = @classes.values.select { |c| c.ancestor_ids(@classes).includes?(tid) }.map(&.class_id)
                if matching.empty?
                  target_ids << tid
                else
                  target_ids.concat(matching)
                end
              end
            end
            target_ids.uniq!

            is_match = allocator.alloc_temp
            instructions << Instruction.encode_load_bool(is_match, false)
            match_done_jumps = [] of Int32
            target_ids.each do |tid|
              tid_r = emit_int32_const_reg(tid.to_i32, allocator, instructions)
              chk_r = emit_native_call(NativeId::TypeIsA, [exc_reg, tid_r], allocator, instructions)
              allocator.free_temp(tid_r)

              j_skip = instructions.size
              instructions << Instruction.encode_jump_if_false(chk_r, 0_i16)
              allocator.free_temp(chk_r)
              instructions << Instruction.encode_load_bool(is_match, true)
              match_done_jumps << instructions.size
              instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
              instructions[j_skip] = Instruction.encode_jump_if_false(chk_r, (instructions.size - j_skip - 1).to_i16)
            end
            md_pos = instructions.size
            match_done_jumps.each { |mj| instructions[mj] = Instruction.encode_branch(Opcode::Jump, 0_u8, (md_pos - mj - 1).to_i16) }

            j_no_match = instructions.size
            instructions << Instruction.encode_jump_if_false(is_match, 0_i16)
            next_rescue_jumps << j_no_match
            allocator.free_temp(is_match)
          else
            caught_unconditional = true
          end

          old_vt : String? = nil
          had_vt = false
          if r_name = resc.name
            had_vt = @var_types.has_key?(r_name)
            old_vt = @var_types[r_name]?
            @var_types[r_name] = inferred_exc_type
            assign_target_value(Crystal::Var.new(r_name), exc_reg, inferred_exc_type, allocator, instructions, fn)
          end

          rb_reg = compile_node(resc.body, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, rb_reg, 0_u8)
          allocator.free_temp(rb_reg)

          if r_name = resc.name
            if had_vt && old_vt
              @var_types[r_name] = old_vt
            else
              @var_types.delete(r_name)
            end
          end

          exit_jumps << instructions.size
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)

          after_resc = instructions.size
          next_rescue_jumps.each do |nj|
            instructions[nj] = Instruction.encode_jump_if_false(instructions[nj].dst, (after_resc - nj - 1).to_i16)
          end
        end
      end

      unless caught_unconditional
        reraise_d = emit_native_call(NativeId::ExcRaise, [exc_reg], allocator, instructions)
        allocator.free_temp(reraise_d)
      end

      allocator.free_temp(exc_reg)
      end_pos = instructions.size
      exit_jumps.each do |ej|
        instructions[ej] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - ej - 1).to_i16)
      end
      dest
    end
  end
end
