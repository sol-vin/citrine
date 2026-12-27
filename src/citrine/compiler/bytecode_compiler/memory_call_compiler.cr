require "compiler/crystal/syntax"
require "./types"
require "../opcode"
require "../register_alloc"

module Citrine
  class BytecodeCompiler
    private def compile_memory_call(
      node : Crystal::Call,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
      dest : UInt8,
      obj_str : String,
    ) : UInt8?
      # IO::Memory.new
      if (obj_str == "IO::Memory" || obj_str.includes?("Memory")) && node.name == "new"
        arg0 = if node.args.size > 0
                 compile_node(node.args[0], allocator, instructions, fn)
               else
                 r = allocator.alloc_temp
                 instructions << Instruction.encode_load_int(r, 64_u16)
                 r
               end
        instr_val = Instruction.call_native_raw(dest, arg0, NativeId::MemoryIONew)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(arg0)
        return dest
      end

      # IO::Memory methods
      io_type = infer_expr_type(node.obj)
      is_io = io_type.try { |it| it.includes?("Memory") || it == "IO" } == true
      if node.obj && is_io && ["to_s", "write_byte", "write", "print", "puts", "rewind", "pos", "size", "clear"].includes?(node.name)
        native_op = case node.name
                    when "write_byte"     then NativeId::MemoryIOWriteByte
                    when "write", "print" then NativeId::MemoryIOWrite
                    when "puts"           then NativeId::MemoryIOPuts
                    when "to_s"           then NativeId::MemoryIOToS
                    when "rewind"         then NativeId::MemoryIORewind
                    when "pos"            then NativeId::MemoryIOPos
                    when "size"           then NativeId::MemoryIOSize
                    when "clear"          then NativeId::MemoryIOClear
                    else                       nil
                    end
        if native_op && (node.name == "to_s" || node.name == "rewind" || node.name == "pos" || node.name == "size" || node.name == "clear" || !node.args.empty?)
          io_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          if node.args.empty?
            instr_val = Instruction.call_native_raw(dest, io_reg, native_op)
            instructions << Instruction.new(instr_val)
          else
            val_reg = compile_node(node.args[0], allocator, instructions, fn)
            seq_base = allocator.alloc_contiguous(2)
            instructions << Instruction.encode_abc(Opcode::Move, seq_base, io_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, val_reg, 0_u8)
            instr_val = Instruction.call_native_raw(dest, seq_base, native_op)
            instructions << Instruction.new(instr_val)
            allocator.free_temp(val_reg)
            allocator.free_temp(seq_base)
            allocator.free_temp((seq_base + 1).to_u8)
          end
          allocator.free_temp(io_reg)
          return dest
        end
      end

      # Pointer value dereference, Box value, or Enum value getter: ptr.value / box.value / enum.value
      if node.name == "value" && node.obj && node.args.empty?
        obj = node.obj.not_nil!
        return nil if user_type_defines_method?(obj, "value")
        recv_t = infer_expr_type(obj)
        if recv_t && recv_t.starts_with?("Box")
          ptr_reg = compile_node(obj, allocator, instructions, fn)
          instr_val = Instruction.call_native_raw(dest, ptr_reg, NativeId::BoxUnbox)
          instructions << Instruction.new(instr_val)
          allocator.free_temp(ptr_reg)
          return dest
        end
        is_pointer = (recv_t && recv_t.starts_with?("Pointer")) ||
                     (obj.is_a?(Crystal::Call) && (obj.name == "malloc" || obj.name == "malloc_atomic")) ||
                     obj.is_a?(Crystal::PointerOf)
        if !is_pointer
          if recv_t && @enums.has_key?(recv_t)
            obj_reg = compile_node(obj, allocator, instructions, fn)
            instructions << Instruction.encode_abc(Opcode::Move, dest, obj_reg, 0_u8)
            allocator.free_temp(obj_reg)
            return dest
          end
          return nil
        end

        get_op = pointer_get_op(recv_t)
        ptr_reg = compile_node(obj, allocator, instructions, fn)
        zero_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(zero_reg, 0_u16)
        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, ptr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, zero_reg, 0_u8)
        instr_val = Instruction.call_native_raw(dest, seq_base, get_op)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(ptr_reg)
        allocator.free_temp(zero_reg)
        allocator.free_temp(seq_base)
        allocator.free_temp((seq_base + 1).to_u8)
        return dest
      end

      # Pointer value assignment: ptr.value = val
      if node.name == "value=" && node.obj && node.args.size == 1 && !user_type_defines_method?(node.obj, "value=")
        recv_t = infer_expr_type(node.obj)
        set_op = case pointer_element_stride(recv_t)
                 when 1 then NativeId::PointerSetU8
                 when 2 then NativeId::PointerSetU16
                 else        NativeId::PointerSet
                 end
        ptr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        zero_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(zero_reg, 0_u16)
        val_reg = compile_node(node.args[0], allocator, instructions, fn)
        seq_base = allocator.alloc_contiguous(3)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, ptr_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, zero_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 2).to_u8, val_reg, 0_u8)
        instr_val = Instruction.call_native_raw(dest, seq_base, set_op)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(ptr_reg)
        allocator.free_temp(zero_reg)
        allocator.free_temp(val_reg)
        3.times { |i| allocator.free_temp((seq_base + i).to_u8) }
        return dest
      end

      # Pointer address: ptr.address
      if node.name == "address" && node.obj && node.args.empty?
        ptr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        instr_val = Instruction.call_native_raw(dest, ptr_reg, NativeId::PointerAddress)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(ptr_reg)
        return dest
      end

      # Pointer(T).malloc(size, [fill_val]) or Pointer(T).malloc_atomic(size)
      if obj_str.starts_with?("Pointer") && (node.name == "malloc" || node.name == "malloc_atomic")
        count_reg = if node.args.size > 0
                      compile_node(node.args[0], allocator, instructions, fn)
                    else
                      r = allocator.alloc_temp
                      instructions << Instruction.encode_load_int(r, 1_u16)
                      r
                    end
        stride = pointer_element_stride(obj_str)
        if stride == 4 && pointer_is_atomic?(obj_str)
          instr_val = Instruction.call_native_raw(dest, count_reg, NativeId::PointerMalloc)
          instructions << Instruction.new(instr_val)
        else
          bytes_reg = if stride == 1
                        count_reg
                      else
                        br = allocator.alloc_temp
                        st_reg = allocator.alloc_temp
                        instructions << Instruction.encode_load_int(st_reg, stride.to_u16)
                        instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, br, count_reg, st_reg)
                        allocator.free_temp(st_reg)
                        br
                      end
          alloc_op = pointer_is_atomic?(obj_str) ? NativeId::UserPointerMallocAtomic : NativeId::UserPointerMallocBytes
          instr_val = Instruction.call_native_raw(dest, bytes_reg, alloc_op)
          instructions << Instruction.new(instr_val)
          allocator.free_temp(bytes_reg) if bytes_reg != count_reg
        end

        set_op = case stride
                 when 1 then NativeId::PointerSetU8
                 when 2 then NativeId::PointerSetU16
                 else        NativeId::PointerSet
                 end

        # Optional fill argument: Pointer(T).malloc(size, value) or block initializer Pointer(T).malloc(size) { |i| ... }
        if node.args.size >= 2 || node.block
          iter_reg = allocator.alloc_temp
          instructions << Instruction.encode_load_int(iter_reg, 0_u16)
          fill_val_static = node.args.size >= 2 ? compile_node(node.args[1], allocator, instructions, fn) : nil

          block_idx_reg = if (blk = node.block) && (ba = blk.args.first?)
                            allocator.allocate_local(ba.name)
                          else
                            nil
                          end

          loop_start = instructions.size
          cond_reg = allocator.alloc_temp
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cond_reg, iter_reg, count_reg)
          exit_j = instructions.size
          instructions << Instruction.encode_jump_if_false(cond_reg, 0_i16)

          elem_val_reg = if blk = node.block
                           if bir = block_idx_reg
                             instructions << Instruction.encode_abc(Opcode::Move, bir, iter_reg, 0_u8)
                           end
                           compile_node(blk.body, allocator, instructions, fn)
                         else
                           fill_val_static.not_nil!
                         end

          seq_base = allocator.alloc_contiguous(3)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, dest, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, iter_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 2).to_u8, elem_val_reg, 0_u8)
          dummy_dst = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(dummy_dst, seq_base, set_op))
          allocator.free_temp(dummy_dst)
          3.times { |k| allocator.free_temp((seq_base + k).to_u8) }
          allocator.free_temp(elem_val_reg) if node.block

          one_reg = allocator.alloc_temp
          instructions << Instruction.encode_load_int(one_reg, 1_u16)
          instructions << Instruction.encode_abc(Opcode::Add, iter_reg, iter_reg, one_reg)
          allocator.free_temp(one_reg)
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (loop_start - instructions.size - 1).to_i16)
          instructions[exit_j] = Instruction.encode_jump_if_false(cond_reg, (instructions.size - exit_j - 1).to_i16)

          allocator.free_temp(cond_reg)
          allocator.free_temp(iter_reg)
          if fvs = fill_val_static
            allocator.free_temp(fvs)
          end
        end

        allocator.free_temp(count_reg)
        return dest
      end

      # Pointer(T).open(size) do |ptr| ... end - block-scoped automatic memory reclamation (RAII)
      if obj_str.starts_with?("Pointer") && node.name == "open" && (block = node.block)
        size_reg = if node.args.size > 0
                     compile_node(node.args[0], allocator, instructions, fn)
                   else
                     r = allocator.alloc_temp
                     instructions << Instruction.encode_load_int(r, 1_u16)
                     r
                   end
        stride = pointer_element_stride(obj_str)
        bytes_reg = if stride == 1
                      size_reg
                    else
                      br = allocator.alloc_temp
                      st_reg = allocator.alloc_temp
                      instructions << Instruction.encode_load_int(st_reg, stride.to_u16)
                      instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, br, size_reg, st_reg)
                      allocator.free_temp(st_reg)
                      allocator.free_temp(size_reg)
                      br
                    end
        ptr_reg = allocator.alloc_temp
        alloc_op = pointer_is_atomic?(obj_str) ? NativeId::UserPointerMallocAtomic : NativeId::UserPointerMallocBytes
        instr_val = Instruction.call_native_raw(ptr_reg, bytes_reg, alloc_op)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(bytes_reg)

        old_local_reg : UInt8? = nil
        old_var_type : String? = nil
        block_arg_name : String? = nil

        if block_arg = block.args.first?
          block_arg_name = block_arg.name
          old_local_reg = allocator.local_map[block_arg.name]?
          old_var_type = @var_types[block_arg.name]?
          allocator.local_map[block_arg.name] = ptr_reg
          @var_types[block_arg.name] = obj_str
        end

        body_dest = compile_node(block.body, allocator, instructions, fn)
        instructions << Instruction.encode_abc(Opcode::Move, dest, body_dest, 0_u8) if body_dest

        if b_name = block_arg_name
          if orig_r = old_local_reg
            allocator.local_map[b_name] = orig_r
          else
            allocator.local_map.delete(b_name)
          end
          if orig_t = old_var_type
            @var_types[b_name] = orig_t
          else
            @var_types.delete(b_name)
          end
        end

        # Automatic deallocation at block exit
        seq_base = allocator.alloc_contiguous(1)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, ptr_reg, 0_u8)
        free_val = Instruction.call_native_raw(allocator.alloc_temp, seq_base, NativeId::PointerFree)
        instructions << Instruction.new(free_val)
        allocator.free_temp(seq_base)
        allocator.free_temp(ptr_reg)
        return dest
      end

      # Pointer(T).new(addr) or Pointer(T).null
      if obj_str.starts_with?("Pointer") && (node.name == "new" || node.name == "null")
        if node.name == "null" || node.args.empty?
          instructions << Instruction.encode_load_int(dest, 0_u16)
          return dest
        end
        addr_reg = compile_node(node.args[0], allocator, instructions, fn)
        instr_val = Instruction.call_native_raw(dest, addr_reg, NativeId::PointerNew)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(addr_reg)
        return dest
      end

      # Box(T).box(val) or Box(T).new(val)
      if (obj_str == "Box" || obj_str.starts_with?("Box(")) && !generic_template_exists?("Box") && (node.name == "box" || node.name == "new") && node.args.size > 0
        val_reg = compile_node(node.args[0], allocator, instructions, fn)
        instr_val = Instruction.call_native_raw(dest, val_reg, NativeId::BoxNew)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(val_reg)
        return dest
      end

      # Box(T).unbox(ptr)
      if (obj_str == "Box" || obj_str.starts_with?("Box(")) && !generic_template_exists?("Box") && node.name == "unbox" && node.args.size > 0
        ptr_reg = compile_node(node.args[0], allocator, instructions, fn)
        instr_val = Instruction.call_native_raw(dest, ptr_reg, NativeId::BoxUnbox)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(ptr_reg)
        return dest
      end

      # Context with block auto-cleanup: vm_context(:name) / make_vm_context(:name) do ... end
      if (node.name == "vm_context" || node.name == "make_vm_context") && (obj_str.empty? || obj_str == "Citrine") && (block = node.block)
        arg_node = node.args.first?
        ctx_val = case arg_node
                  when Crystal::SymbolLiteral then arg_node.value
                  when Crystal::StringLiteral then arg_node.value
                  else                             arg_node.to_s
                  end
        s_idx = add_string(ctx_val)
        ctx_reg = allocator.alloc_temp
        c_idx = add_constant(ConstValue.new(ConstType::String, int_val: s_idx, str_val: ctx_val))
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, ctx_reg, c_idx.to_u16)
        instr_val = Instruction.call_native_raw(dest, ctx_reg, NativeId::ContextSet)
        instructions << Instruction.new(instr_val)

        # Compile body of block inside context with scoped block-local variable cleanup
        saved_locals = allocator.local_map.dup
        body_reg = compile_node(block.body, allocator, instructions, fn)
        allocator.free_temp(body_reg)
        allocator.local_map.each do |lname, lreg|
          unless saved_locals.has_key?(lname)
            allocator.free_temp(lreg)
          end
        end
        allocator.restore_locals(saved_locals)
        allocator.dead_temp_registers.each do |dead_r|
          next if dead_r == dest || dead_r == ctx_reg
          instructions << Instruction.encode_load_int(dead_r, 0_u16)
        end

        # Auto-rewind/clear context arena on block exit
        clear_val = Instruction.call_native_raw(dest, ctx_reg, NativeId::ContextClear)
        instructions << Instruction.new(clear_val)
        allocator.free_temp(ctx_reg)
        return dest
      end

      # Context Clear: clear_vm_context(:name) / reset_vm_context(:name)
      if (node.name == "clear_vm_context" || node.name == "reset_vm_context") && (obj_str.empty? || obj_str == "Citrine")
        arg_node = node.args.first?
        ctx_val = case arg_node
                  when Crystal::SymbolLiteral then arg_node.value
                  when Crystal::StringLiteral then arg_node.value
                  else                             arg_node.to_s
                  end
        s_idx = add_string(ctx_val)
        ctx_reg = allocator.alloc_temp
        c_idx = add_constant(ConstValue.new(ConstType::String, int_val: s_idx, str_val: ctx_val))
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, ctx_reg, c_idx.to_u16)
        instr_val = Instruction.call_native_raw(dest, ctx_reg, NativeId::ContextClear)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(ctx_reg)
        return dest
      end

      # Memory Stats: Citrine::Memory.stats / Citrine::Memory.heap_bytes / memory_stats
      if ((node.name == "stats" || node.name == "heap_bytes") && obj_str.ends_with?("Memory")) || node.name == "memory_stats"
        zero_reg = allocator.alloc_temp
        instructions << Instruction.encode_load_int(zero_reg, 0_u16)
        instr_val = Instruction.call_native_raw(dest, zero_reg, NativeId::MemoryStats)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(zero_reg)
        return dest
      end

      # Context Switch: set_vm_context(:name) / vm_context(:name)
      if (node.name == "set_vm_context" || node.name == "vm_context") && (obj_str.empty? || obj_str == "Citrine")
        arg_node = node.args.first?
        ctx_val = case arg_node
                  when Crystal::SymbolLiteral then arg_node.value
                  when Crystal::StringLiteral then arg_node.value
                  else                             arg_node.to_s
                  end
        s_idx = add_string(ctx_val)
        ctx_reg = allocator.alloc_temp
        c_idx = add_constant(ConstValue.new(ConstType::String, int_val: s_idx, str_val: ctx_val))
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, ctx_reg, c_idx.to_u16)
        instr_val = Instruction.call_native_raw(dest, ctx_reg, NativeId::ContextSet)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(ctx_reg)
        return dest
      end

      # Pointer.free(ptr), GC.free(ptr), or ptr.free
      is_static_free = (obj_str.starts_with?("Pointer") || obj_str == "GC" || obj_str.ends_with?("::GC")) && node.args.size > 0
      if (node.name == "free") && (is_static_free || (node.obj && node.args.empty?))
        ptr_target = is_static_free ? node.args[0] : node.obj.not_nil!
        ptr_reg = compile_node(ptr_target, allocator, instructions, fn)
        seq_base = allocator.alloc_contiguous(1)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, ptr_reg, 0_u8)
        instr_val = Instruction.call_native_raw(dest, seq_base, NativeId::PointerFree)
        instructions << Instruction.new(instr_val)
        allocator.free_temp(ptr_reg)
        allocator.free_temp(seq_base)
        return dest
      end

      # GC module API: GC.collect, GC.enable, GC.disable, GC.stats, GC.malloc, GC.malloc_atomic, GC.free
      if obj_str == "GC" || obj_str.ends_with?("::GC")
        case node.name
        when "collect"
          allocator.dead_temp_registers.each do |dead_r|
            next if dead_r == dest
            instructions << Instruction.encode_load_int(dead_r, 0_u16)
          end
          zero_reg = allocator.alloc_temp
          instructions << Instruction.encode_load_int(zero_reg, 0_u16)
          instructions << Instruction.new(Instruction.call_native_raw(dest, zero_reg, NativeId::GCCycle))
          allocator.free_temp(zero_reg)
          return dest
        when "enable"
          zero_reg = allocator.alloc_temp
          instructions << Instruction.encode_load_int(zero_reg, 0_u16)
          instructions << Instruction.new(Instruction.call_native_raw(dest, zero_reg, NativeId::GCEnable))
          allocator.free_temp(zero_reg)
          return dest
        when "disable"
          zero_reg = allocator.alloc_temp
          instructions << Instruction.encode_load_int(zero_reg, 0_u16)
          instructions << Instruction.new(Instruction.call_native_raw(dest, zero_reg, NativeId::GCDisable))
          allocator.free_temp(zero_reg)
          return dest
        when "stats"
          zero_reg = allocator.alloc_temp
          instructions << Instruction.encode_load_int(zero_reg, 0_u16)
          instructions << Instruction.new(Instruction.call_native_raw(dest, zero_reg, NativeId::GCStats))
          allocator.free_temp(zero_reg)
          return dest
        when "malloc"
          sz_reg = node.args.empty? ? begin
            r = allocator.alloc_temp
            instructions << Instruction.encode_load_int(r, 16_u16)
            r
          end : compile_node(node.args[0], allocator, instructions, fn)
          instructions << Instruction.new(Instruction.call_native_raw(dest, sz_reg, NativeId::PointerMallocBytes))
          allocator.free_temp(sz_reg)
          return dest
        when "malloc_atomic"
          sz_reg = node.args.empty? ? begin
            r = allocator.alloc_temp
            instructions << Instruction.encode_load_int(r, 16_u16)
            r
          end : compile_node(node.args[0], allocator, instructions, fn)
          instructions << Instruction.new(Instruction.call_native_raw(dest, sz_reg, NativeId::PointerMallocAtomic))
          allocator.free_temp(sz_reg)
          return dest
        when "free"
          if node.args.size > 0
            ptr_reg = compile_node(node.args[0], allocator, instructions, fn)
            seq_base = allocator.alloc_contiguous(1)
            instructions << Instruction.encode_abc(Opcode::Move, seq_base, ptr_reg, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::PointerFree))
            allocator.free_temp(ptr_reg)
            allocator.free_temp(seq_base)
            return dest
          end
        end
      end

      # GC::Stats field accessors: stats.heap_size / .free_bytes / .unmapped_bytes / .total_bytes
      if node.obj && node.args.empty? && ["heap_size", "free_bytes", "unmapped_bytes", "total_bytes"].includes?(node.name)
        recv_t = infer_expr_type(node.obj)
        if recv_t == "GC::Stats" || (node.obj.is_a?(Crystal::Call) && node.obj.as(Crystal::Call).name == "stats")
          f_idx = case node.name
                  when "heap_size"      then 0_u8
                  when "free_bytes"     then 1_u8
                  when "unmapped_bytes" then 2_u8
                  else                       3_u8
                  end
          st_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          instructions << Instruction.encode_rrr(Opcode::Collection, CollectionSubOp::FieldGet.value, dest, st_reg, f_idx)
          allocator.free_temp(st_reg)
          return dest
        end
      end

      nil
    end
  end
end
