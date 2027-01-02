require "compiler/crystal/syntax"
require "./types"
require "../opcode"
require "../register_alloc"
require "../stdlib_prelude"

module Citrine
  class BytecodeCompiler
    # Stages `arg_regs` into a contiguous temporary window (or passes a single argument register
    # directly for 1-arg native calls), emits `Opcode::CallNative`, frees staging registers, and returns `out_reg`.
    private def emit_native_call(
      native_id : NativeId,
      arg_regs : Array(UInt8),
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      dest : UInt8? = nil,
    ) : UInt8
      out_reg = dest || allocator.alloc_temp
      case arg_regs.size
      when 0
        instructions << Instruction.new(Instruction.call_native_raw(out_reg, 0_u8, native_id))
      when 1
        instructions << Instruction.new(Instruction.call_native_raw(out_reg, arg_regs[0], native_id))
      else
        seq_base = allocator.alloc_contiguous(arg_regs.size)
        arg_regs.each_with_index do |ar, idx|
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + idx).to_u8, ar, 0_u8)
        end
        instructions << Instruction.new(Instruction.call_native_raw(out_reg, seq_base, native_id))
        arg_regs.size.times { |idx| allocator.free_temp((seq_base + idx).to_u8) }
      end
      out_reg
    end

    # Strips unreferenced `StdlibPrelude` methods (`Exception#*`, `BitArray#*`, `Set__*#*`, `Deque__*#*`)
    # before optimization and `.cbc` serialization, keeping user-defined functions intact.
    private def prune_unreachable_stdlib_functions!
      return if @functions.empty?
      return unless @functions.any? { |fn| StdlibPrelude.stdlib_function_name?(fn.name) }

      roots = [] of Int32
      @functions.each_with_index do |fn, idx|
        roots << idx unless StdlibPrelude.stdlib_function_name?(fn.name)
      end
      @strings.each do |s|
        if s.starts_with?("citrine:fin:")
          parts = s.split(":")
          if parts.size == 4 && (fidx = parts[3].to_i32?)
            roots << fidx if fidx >= 0 && fidx < @functions.size
          end
        end
      end

      reachable = Set(Int32).new
      worklist = roots.dup

      while fn_idx = worklist.pop?
        next unless reachable.add?(fn_idx)
        insts = @functions[fn_idx].instructions
        reg_const = Hash(UInt8, Int32).new

        insts.each do |inst|
          case inst.opcode
          when Opcode::LoadImm
            case inst.subop
            when LoadImmSubOp::Int16.value
              rv = inst.imm16.to_i32
              reg_const[inst.dst] = rv >= 0x8000 ? rv - 0x10000 : rv
            when LoadImmSubOp::UInt16.value
              reg_const[inst.dst] = inst.imm16.to_i32
            when LoadImmSubOp::Zero.value, LoadImmSubOp::Nil.value
              reg_const[inst.dst] = 0
            else
              reg_const.delete(inst.dst)
            end
          when Opcode::Move
            if inst.subop == MoveSubOp::Move32.value && reg_const.has_key?(inst.a)
              reg_const[inst.dst] = reg_const[inst.a]
            else
              reg_const.delete(inst.dst)
            end
          when Opcode::Call
            return if inst.subop == CallSubOp::Indirect.value || inst.subop == CallSubOp::TailcallIndirect.value
            tgt = inst.imm16.to_i32
            worklist << tgt if tgt >= 0 && tgt < @functions.size && !reachable.includes?(tgt)
          when Opcode::FiberOp
            if inst.subop == FiberSubOp::Spawn.value
              tgt = inst.imm16.to_i32
              worklist << tgt if tgt >= 0 && tgt < @functions.size && !reachable.includes?(tgt)
            end
          when Opcode::CallNative
            nid = inst.b > 0 ? inst.b.to_i32 : (inst.imm16.to_i32 & 0xFF)
            if nid == NativeId::ProcNew.value.to_i32
              if p_tgt = reg_const[inst.a]?
                worklist << p_tgt if p_tgt >= 0 && p_tgt < @functions.size && !reachable.includes?(p_tgt)
              else
                return
              end
            end
            reg_const.delete(inst.dst)
          when Opcode::Jump
            return if inst.subop == JumpSubOp::JumpReg.value || inst.subop == JumpSubOp::JumpTable.value
          else
            reg_const.delete(inst.dst)
          end
        end
      end

      return if reachable.size == @functions.size

      old_to_new = Array(Int32).new(@functions.size, -1)
      surviving = Array(CompiledFunction).new(reachable.size)
      @functions.each_with_index do |fn, old_idx|
        if reachable.includes?(old_idx)
          old_to_new[old_idx] = surviving.size
          surviving << fn
        end
      end

      surviving.each do |fn|
        insts = fn.instructions
        def_pc = Hash(UInt8, Tuple(Int32, Int32)).new
        insts.each_with_index do |inst, pc|
          case inst.opcode
          when Opcode::LoadImm
            case inst.subop
            when LoadImmSubOp::Int16.value
              rv = inst.imm16.to_i32
              def_pc[inst.dst] = {pc, rv >= 0x8000 ? rv - 0x10000 : rv}
            when LoadImmSubOp::UInt16.value
              def_pc[inst.dst] = {pc, inst.imm16.to_i32}
            when LoadImmSubOp::Zero.value
              def_pc[inst.dst] = {pc, 0}
            else
              def_pc.delete(inst.dst)
            end
          when Opcode::Call
            old_t = inst.imm16.to_i32
            if old_t >= 0 && old_t < old_to_new.size && old_to_new[old_t] >= 0
              insts[pc] = Instruction.encode_r_imm(Opcode::Call, inst.subop, inst.dst, old_to_new[old_t].to_u16)
            end
            def_pc.clear
          when Opcode::FiberOp
            if inst.subop == FiberSubOp::Spawn.value
              old_t = inst.imm16.to_i32
              if old_t >= 0 && old_t < old_to_new.size && old_to_new[old_t] >= 0
                insts[pc] = Instruction.encode_spawn_fiber(inst.dst, old_to_new[old_t].to_u16)
              end
            end
            def_pc.clear
          when Opcode::CallNative
            nid = inst.b > 0 ? inst.b.to_i32 : (inst.imm16.to_i32 & 0xFF)
            if nid == NativeId::ProcNew.value.to_i32
              if entry = def_pc[inst.a]?
                d_idx, old_fidx = entry
                if old_fidx >= 0 && old_fidx < old_to_new.size && old_to_new[old_fidx] >= 0
                  insts[d_idx] = Instruction.encode_load_int(inst.a, old_to_new[old_fidx])
                end
              end
            end
            def_pc.clear
          when Opcode::Jump, Opcode::BranchZ, Opcode::BranchCmp, Opcode::LoopDecBr
            def_pc.clear
          else
            def_pc.delete(inst.dst)
          end
        end
      end

      @strings.map! do |s|
        if s.starts_with?("citrine:fin:")
          parts = s.split(":")
          if parts.size == 4 && (old_f = parts[3].to_i32?) && old_f >= 0 && old_f < old_to_new.size && old_to_new[old_f] >= 0
            "citrine:fin:#{parts[2]}:#{old_to_new[old_f]}"
          else
            s
          end
        else
          s
        end
      end

      remapped_indices = Hash(String, Int32).new
      @function_indices.each do |k, old_i|
        if old_i >= 0 && old_i < old_to_new.size && (new_i = old_to_new[old_i]) >= 0
          remapped_indices[k] = new_i
        end
      end
      @functions = surviving
      @function_indices = remapped_indices
      surviving.each_with_index do |fn, idx|
        @function_indices[fn.name] ||= idx
      end
    end
  end
end
