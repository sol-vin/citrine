require "../mips/mips_emitter"
require "../compiler/opcode"
require "../compiler/cbc_container"
require "../runtime/memory_map"
require "./program_profile"
require "./c_abi_linker"
require "./rodata_segment_builder"

module Citrine
  module ISO
    # Translates Citrine-32 bytecode (.cbc) into native MIPS R5900 machine code
    # for direct execution on the PlayStation 2 Emotion Engine CPU (294.912 MHz)
    # and COP1 Single-Precision IEEE-754 FPU.
    class MipsCompiler
      alias MipsEmitter = Citrine::MIPS::MipsEmitter
      alias MemoryMap = Citrine::Runtime::MemoryMap
      alias ObjectLayout = Citrine::Runtime::ObjectLayout
      include Citrine::MIPS

      REG_BASE_SPRAM  = MemoryMap::SPRAM_BASE | MemoryMap::SPRAM_REG_WINDOW_BASE.to_u32
      CACHE_PHYS_REGS = StaticArray[T5, T6, T7]

      alias FunctionMeta = CbcContainer::FunctionEntry
      alias ConstMeta = CbcContainer::ConstEntry

      getter fns = [] of FunctionMeta
      getter constants = [] of ConstMeta
      getter strings = [] of String
      getter raw_instructions = [] of UInt32
      getter func_table_addr : UInt32 = 0_u32
      getter main_fn_idx : Int32? = nil
      property overlay_mode : Bool = false
      property extra_root_names : Array(String) = [] of String
      property profile : ProgramProfile? = nil
      property c_link_plan : CAbiLinker::LinkPlan? = nil
      property release_mode : Bool = false

      # Basic-block write-through virtual register cache in R5900 caller-saved $t5..$t7.
      # Every store still writes through to SPRAM ($fp) so GC root scanning and GDB inspection
      # remain exact at every instruction boundary, while back-to-back reads hit $t5..$t7 / $zero!
      @cached_vregs : StaticArray(Int32, 3) = StaticArray[-1, -1, -1]
      @zero_vregs : Set(UInt8) = Set(UInt8).new
      @bb_known_ints : Hash(UInt8, Int32) = Hash(UInt8, Int32).new
      @cache_slot_cursor : Int32 = 0
      @emitted_div_zero : Bool = false

      def self.compile(
        cbc_bytes : Bytes,
        emitter : MipsEmitter,
        rodata : RodataResult,
      ) : MipsCompiler?
        compiler = new
        compiler.load_cbc(cbc_bytes)
        compiler.compile_all(emitter, rodata)
        compiler
      end

      def load_cbc(bytes : Bytes)
        decoded = CbcContainer.decode(bytes)
        return unless decoded

        @strings = decoded.strings
        @constants = decoded.constants
        @fns = decoded.functions
        @raw_instructions = decoded.raw_instructions
        @main_fn_idx = @fns.index { |f| f.name == "__main__" }
      end

      private def invalidate_vreg_cache!
        @cached_vregs = StaticArray[-1, -1, -1]
        @zero_vregs.clear
        @bb_known_ints.clear
        @cache_slot_cursor = 0
      end

      private def evict_vreg(vreg : UInt8)
        @zero_vregs.delete(vreg)
        @bb_known_ints.delete(vreg)
        vi = vreg.to_i32
        3.times do |i|
          @cached_vregs[i] = -1 if @cached_vregs[i] == vi
        end
      end

      private def load_vreg(vreg : UInt8, phys_dst : Int32, emitter : MipsEmitter)
        if @zero_vregs.includes?(vreg)
          emitter.move(phys_dst, ZERO)
          return
        end
        vi = vreg.to_i32
        3.times do |i|
          if @cached_vregs[i] == vi
            c_phys = CACHE_PHYS_REGS[i]
            emitter.move(phys_dst, c_phys) if phys_dst != c_phys
            return
          end
        end
        emitter.lw(phys_dst, (vi * 4), FP)
        slot = @cache_slot_cursor
        @cache_slot_cursor = (slot + 1) % 3
        c_phys = CACHE_PHYS_REGS[slot]
        emitter.move(c_phys, phys_dst) if c_phys != phys_dst
        @cached_vregs[slot] = vi
      end

      private def store_vreg(vreg : UInt8, phys_src : Int32, emitter : MipsEmitter)
        vi = vreg.to_i32
        if phys_src == ZERO
          store_vreg_zero(vreg, emitter)
          return
        end
        emitter.sw(phys_src, (vi * 4), FP)
        @zero_vregs.delete(vreg)
        @bb_known_ints.delete(vreg)
        existing_slot = -1
        3.times do |i|
          if @cached_vregs[i] == vi
            existing_slot = i
            break
          end
        end
        slot = existing_slot >= 0 ? existing_slot : begin
          s = @cache_slot_cursor
          @cache_slot_cursor = (s + 1) % 3
          s
        end
        c_phys = CACHE_PHYS_REGS[slot]
        emitter.move(c_phys, phys_src) if c_phys != phys_src
        @cached_vregs[slot] = vi
      end

      private def store_vreg_zero(vreg : UInt8, emitter : MipsEmitter)
        vi = vreg.to_i32
        emitter.sw(ZERO, (vi * 4), FP)
        3.times do |i|
          @cached_vregs[i] = -1 if @cached_vregs[i] == vi
        end
        @zero_vregs << vreg
        @bb_known_ints[vreg] = 0
      end

      private def store_freg(vreg : UInt8, fpu_src : Int32, emitter : MipsEmitter)
        emitter.swc1(fpu_src, (vreg.to_i32 * 4), FP)
        evict_vreg(vreg)
      end

      def compile_all(emitter : MipsEmitter, rodata : RodataResult)
        return if @fns.empty?
        @emitted_div_zero = false

        fin_entries = [] of Tuple(UInt32, Int32)
        div0_cid = 0x0FFF_u32
        @strings.each do |s|
          if s.starts_with?("citrine:fin:")
            parts = s.split(":")
            if parts.size == 4
              if (cid = parts[2].to_u32?) && (fidx = parts[3].to_i32?)
                fin_entries << {cid, fidx}
              end
            end
          elsif s.starts_with?("citrine:div0_cid:")
            if cid = s.split(":")[2]?.try(&.to_u32?)
              div0_cid = cid
            end
          end
        end

        reachable = compute_reachable_functions(fin_entries)

        # Function Pointer Table Jump Trampoline (strictly 8 bytes per entry so fn_idx * 8 stays invariant!)
        emitter.label("citrine_func_table")
        @fns.each_with_index do |_, i|
          if reachable.includes?(i)
            emitter.j("fn_#{i}")
          else
            emitter.jr(RA)
          end
          emitter.nop
        end

        # Exact 16B-aligned frame byte size table per fn_idx (used by Indirect Call & Citrine_ProcCall)
        emitter.label("citrine_func_frame_bytes")
        @fns.each do |fn_m|
          f_regs = Math.max(fn_m.num_regs.to_i32, fn_m.argc.to_i32 + 4)
          f_bytes = (((f_regs * 4) + 15) & ~15).to_u32
          emitter.emit(f_bytes)
        end
        emitter.emit(256_u32)

        @fns.each_with_index do |fn_meta, fn_idx|
          next unless reachable.includes?(fn_idx)
          compile_function(fn_idx, fn_meta, emitter, rodata)
        end

        if !fin_entries.empty? && !emitter.labels.has_key?("citrine_dispatch_finalizer")
          emitter.label("citrine_dispatch_finalizer")
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(FP, 40, SP)
          emitter.sw(S0, 36, SP)
          emitter.sw(S1, 32, SP)
          emitter.sw(S2, 28, SP)
          emitter.sw(S3, 24, SP)
          emitter.move(S0, A0)
          emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
          emitter.lw(S1, MemoryMap::SPRAM_ACTIVE_REG_END, T0)
          emitter.lw(S2, MemoryMap::SPRAM_OVERFLOW_PTR, T0)

          # Compute safe caller_bytes in S3 so finalizer never overwrites $r64..$r255 of interrupted caller!
          emitter.li(S3, 256)
          emitter.sltu(T1, FP, T0)
          emitter.bnez(T1, "fin_caller_rdram")
          emitter.nop
          emitter.subu(T2, S1, FP)
          emitter.addiu(T2, T2, 15)
          emitter.addiu(T3, ZERO, -16)
          emitter.and_(T2, T2, T3)
          emitter.sltu(T1, S3, T2)
          emitter.beqz(T1, "fin_caller_ready")
          emitter.nop
          emitter.move(S3, T2)
          emitter.jump("fin_caller_ready")
          emitter.nop

          emitter.label("fin_caller_rdram")
          emitter.lui(T1, (MemoryMap::FIBER_SLOTS_BASE >> 16).to_i32)
          emitter.sltu(T1, FP, T1)
          emitter.beqz(T1, "fin_caller_fiber")
          emitter.nop
          emitter.subu(T2, S2, FP)
          emitter.addiu(T2, T2, 15)
          emitter.addiu(T3, ZERO, -16)
          emitter.and_(T2, T2, T3)
          emitter.sltu(T1, S3, T2)
          emitter.beqz(T1, "fin_caller_ready")
          emitter.nop
          emitter.move(S3, T2)
          emitter.jump("fin_caller_ready")
          emitter.nop

          emitter.label("fin_caller_fiber")
          emitter.li(S3, 1024)

          emitter.label("fin_caller_ready")
          emitter.lw(T0, ObjectLayout::OFF_FLAGS_TAG, S0)
          emitter.andi(T0, T0, 0xFFFF)
          fin_entries.uniq.each_with_index do |(cid, fidx), idx|
            emitter.ori(T1, ZERO, cid.to_i32)
            emitter.bne(T0, T1, "fin_skip_#{idx}")
            emitter.nop
            callee_regs = (fidx >= 0 && fidx < @fns.size) ? Math.max(@fns[fidx].num_regs.to_i32, 8) : 16
            callee_bytes = ((callee_regs * 4) + 15) & ~15
            emitter.move(A0, S3)
            emitter.li(A1, callee_bytes)
            emitter.call("Citrine_FrameAdvance")
            emitter.sw(S0, 0, V1)
            emitter.move(FP, V1)
            emitter.jal("fn_#{fidx}")
            emitter.nop
            emitter.jump("fin_disp_done")
            emitter.nop
            emitter.label("fin_skip_#{idx}")
          end
          emitter.label("fin_disp_done")
          emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
          emitter.sw(S1, MemoryMap::SPRAM_ACTIVE_REG_END, T0)
          emitter.sw(S2, MemoryMap::SPRAM_OVERFLOW_PTR, T0)
          emitter.lw(S3, 24, SP)
          emitter.lw(S2, 28, SP)
          emitter.lw(S1, 32, SP)
          emitter.lw(S0, 36, SP)
          emitter.lw(FP, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        end

        if @emitted_div_zero && !emitter.labels.has_key?("citrine_raise_div_zero")
          emitter.label("citrine_raise_div_zero")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.jump("div0_after_msg")
          emitter.nop
          emitter.label("div0_err_str")
          emitter.emit_string("Division by zero")
          emitter.label("div0_after_msg")
          emitter.li(A0, div0_cid)
          emitter.ori(A1, ZERO, 1)
          emitter.move(A2, ZERO)
          emitter.call("Citrine_ObjectNew")
          emitter.la(T0, "div0_err_str")
          emitter.sw(T0, 0, V0)
          emitter.move(A0, V0)
          emitter.lw(RA, 28, SP)
          emitter.addiu(SP, SP, 32)
          emitter.jump("Citrine_ExcRaise")
          emitter.nop
        end

        @constants.each_with_index do |cm, const_idx|
          if cm.type == ConstType::String && !rodata.const_str_addrs.has_key?(const_idx)
            emitter.label("str_const_#{const_idx}")
            emitter.emit_string(cm.str_val)
          end
        end

        emit_c_abi_bridges(emitter)
      end

      # Computes transitive function reachability from `__main__` and registered finalizers.
      # If `__main__` is absent or empty (e.g., library-only unit spec) or `Call::Indirect` is used,
      # keeps all functions reachable.
      private def compute_reachable_functions(fin_entries : Array(Tuple(UInt32, Int32))) : Set(Int32)
        all_set = (0...@fns.size).to_set
        m_idx = @main_fn_idx
        return all_set unless m_idx

        reachable = Set(Int32).new
        worklist = [m_idx]
        fin_entries.each { |(_, fidx)| worklist << fidx if fidx >= 0 && fidx < @fns.size }
        if prof = @profile
          prof.c_exports.each { |exp| worklist << exp.fn_idx if exp.fn_idx >= 0 && exp.fn_idx < @fns.size }
        end
        unless @extra_root_names.empty?
          @fns.each_with_index do |fn_m, idx|
            worklist << idx if @extra_root_names.includes?(fn_m.name)
          end
        end

        while fn_idx = worklist.pop?
          next unless reachable.add?(fn_idx)
          fn = @fns[fn_idx]
          slice = @raw_instructions[fn.offset, fn.count]
          known_reg_ints = Hash(UInt8, Int32).new

          slice.each do |raw|
            inst = Instruction.new(raw)
            case inst.opcode
            when Opcode::LoadImm
              case inst.subop
              when LoadImmSubOp::Int16.value
                rv = inst.imm16.to_i32
                known_reg_ints[inst.dst] = rv >= 0x8000 ? rv - 0x10000 : rv
              when LoadImmSubOp::UInt16.value
                known_reg_ints[inst.dst] = inst.imm16.to_i32
              when LoadImmSubOp::Zero.value, LoadImmSubOp::Nil.value
                known_reg_ints[inst.dst] = 0
              else
                known_reg_ints.delete(inst.dst)
              end
            when Opcode::LoadConst
              cidx = inst.imm16.to_i32
              if cidx >= 0 && cidx < @constants.size && @constants[cidx].type == ConstType::Int32
                known_reg_ints[inst.dst] = @constants[cidx].int_val
              else
                known_reg_ints.delete(inst.dst)
              end
            when Opcode::Move
              if inst.subop == MoveSubOp::Move32.value && known_reg_ints.has_key?(inst.a)
                known_reg_ints[inst.dst] = known_reg_ints[inst.a]
              else
                known_reg_ints.delete(inst.dst)
              end
            when Opcode::Call
              if inst.subop == CallSubOp::Indirect.value || inst.subop == CallSubOp::TailcallIndirect.value
                return all_set
              end
              tgt = inst.imm16.to_i32
              worklist << tgt if tgt >= 0 && tgt < @fns.size && !reachable.includes?(tgt)
            when Opcode::FiberOp
              if inst.subop == FiberSubOp::Spawn.value
                tgt = inst.imm16.to_i32
                worklist << tgt if tgt >= 0 && tgt < @fns.size && !reachable.includes?(tgt)
              end
            when Opcode::CallNative
              nid = inst.b > 0 ? inst.b.to_i32 : (inst.imm16.to_i32 & 0xFF)
              if nid == NativeId::ProcNew.value.to_i32
                if p_tgt = known_reg_ints[inst.a]?
                  worklist << p_tgt if p_tgt >= 0 && p_tgt < @fns.size && !reachable.includes?(p_tgt)
                else
                  return all_set
                end
              end
              known_reg_ints.delete(inst.dst)
            when Opcode::Jump
              return all_set if inst.subop == JumpSubOp::JumpReg.value || inst.subop == JumpSubOp::JumpTable.value
            else
              known_reg_ints.delete(inst.dst)
            end
          end
        end

        reachable
      end

      private def compile_function(
        fn_idx : Int32,
        fn : FunctionMeta,
        emitter : MipsEmitter,
        rodata : RodataResult,
      )
        invalidate_vreg_cache!
        emitter.label("fn_#{fn_idx}")
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)

        instr_slice = @raw_instructions[fn.offset, fn.count]
        max_pc = fn.count.to_i32

        targets = Set(Int32).new
        instr_slice.each_with_index do |raw, pc|
          instr = Instruction.new(raw)
          case instr.opcode
          when Opcode::Jump
            tgt = if instr.subop == JumpSubOp::JumpRel24.value
                    pc + 1 + instr.jump_offset24
                  elsif instr.subop == JumpSubOp::JumpRel16.value
                    pc + 1 + instr.branch_offset.to_i32
                  else
                    -1
                  end
            targets << tgt if tgt >= 0 && tgt <= max_pc
          when Opcode::BranchZ, Opcode::LoopDecBr
            tgt = pc + 1 + instr.branch_offset.to_i32
            targets << tgt if tgt >= 0 && tgt <= max_pc
          when Opcode::BranchCmp
            tgt = pc + 1 + instr.offset8.to_i32
            targets << tgt if tgt >= 0 && tgt <= max_pc
          when Opcode::CallNative
            if (raw & 0xFF_u32) == NativeId::ExcPush.value.to_u32
              rel = (instr.dst.to_i32 << 8) | instr.a.to_i32
              tgt = pc + 1 + rel
              targets << tgt if tgt >= 0 && tgt <= max_pc
            end
          end
        end

        instr_slice.each_with_index do |raw, pc|
          if targets.includes?(pc)
            invalidate_vreg_cache!
            emitter.label("fn_#{fn_idx}_pc_#{pc}")
          end

          instr = Instruction.new(raw)
          emit_instruction(fn_idx, pc, instr, fn, emitter, rodata)
        end

        if targets.includes?(max_pc)
          invalidate_vreg_cache!
          emitter.label("fn_#{fn_idx}_pc_#{max_pc}")
        end
        emitter.move(V0, ZERO)
        emitter.lw(RA, 28, SP)
        emitter.addiu(SP, SP, 32)
        emitter.jr(RA)
        emitter.nop
      end

      private def emit_instruction(
        fn_idx : Int32,
        pc : Int32,
        instr : Instruction,
        fn : FunctionMeta,
        emitter : MipsEmitter,
        rodata : RodataResult,
      )
        op = instr.opcode
        dst = instr.dst
        a = instr.a
        b = instr.b
        subop = instr.subop

        case op
        when Opcode::Sys
          case subop
          when 0, 6, 7
            emitter.nop
          when 1
            invalidate_vreg_cache!
            emitter.jump("frame_loop")
          when 2
            emitter.break_inst
          when 3, 4, 5
            emitter.sync_p
          else
            emitter.nop
          end
        when Opcode::Move
          case subop
          when 3 # Cmovz
            skip_lbl = "cmovz_skip_#{fn_idx}_#{pc}"
            load_vreg(b, T1, emitter)
            emitter.bnez(T1, skip_lbl)
            emitter.nop
            emitter.lw(T0, (a.to_i32 * 4), FP)
            emitter.sw(T0, (dst.to_i32 * 4), FP)
            emitter.label(skip_lbl)
            evict_vreg(dst)
          when 4 # Cmovn
            skip_lbl = "cmovn_skip_#{fn_idx}_#{pc}"
            load_vreg(b, T1, emitter)
            emitter.beqz(T1, skip_lbl)
            emitter.nop
            emitter.lw(T0, (a.to_i32 * 4), FP)
            emitter.sw(T0, (dst.to_i32 * 4), FP)
            emitter.label(skip_lbl)
            evict_vreg(dst)
          when 5 # Swap
            load_vreg(dst, T0, emitter)
            load_vreg(a, T1, emitter)
            store_vreg(dst, T1, emitter)
            store_vreg(a, T0, emitter)
          else
            prev_known = @bb_known_ints[a]?
            load_vreg(a, T0, emitter)
            store_vreg(dst, T0, emitter)
            @bb_known_ints[dst] = prev_known if prev_known
          end
        when Opcode::LoadImm
          case subop
          when 0 # Nil
            store_vreg_zero(dst, emitter)
          when 1 # Bool
            if instr.imm16 == 0_u16
              store_vreg_zero(dst, emitter)
            else
              emitter.ori(T0, ZERO, instr.imm16.to_i32)
              store_vreg(dst, T0, emitter)
              @bb_known_ints[dst] = instr.imm16.to_i32
            end
          when 2 # Int16
            raw_imm = instr.imm16.to_i32
            signed_imm = raw_imm >= 0x8000 ? raw_imm - 0x10000 : raw_imm
            if signed_imm == 0
              store_vreg_zero(dst, emitter)
            else
              emitter.li(T0, signed_imm)
              store_vreg(dst, T0, emitter)
              @bb_known_ints[dst] = signed_imm
            end
          when 3, 5 # UInt16, Zero
            if instr.imm16 == 0_u16
              store_vreg_zero(dst, emitter)
            else
              emitter.li(T0, instr.imm16.to_i32)
              store_vreg(dst, T0, emitter)
              @bb_known_ints[dst] = instr.imm16.to_i32
            end
          when 4 # Upper16
            emitter.lui(T0, instr.imm16.to_i32)
            store_vreg(dst, T0, emitter)
            @bb_known_ints[dst] = (instr.imm16.to_i32 << 16)
          when 6 # MinusOne
            emitter.li(T0, -1)
            store_vreg(dst, T0, emitter)
            @bb_known_ints[dst] = -1
          else
            emitter.li(T0, instr.imm16.to_i32)
            store_vreg(dst, T0, emitter)
            @bb_known_ints[dst] = instr.imm16.to_i32
          end
        when Opcode::LoadConst
          const_idx = instr.imm16.to_i32
          if const_idx >= 0 && const_idx < @constants.size
            cm = @constants[const_idx]
            if cm.type == ConstType::String
              if str_addr = rodata.const_str_addrs[const_idx]?
                emitter.li(T0, str_addr)
              else
                emitter.la(T0, "str_const_#{const_idx}")
              end
              store_vreg(dst, T0, emitter)
            elsif cm.u32_val == 0_u32
              store_vreg_zero(dst, emitter)
            else
              emitter.li(T0, cm.u32_val)
              store_vreg(dst, T0, emitter)
              @bb_known_ints[dst] = cm.int_val if cm.type == ConstType::Int32
            end
          else
            store_vreg_zero(dst, emitter)
          end
        when Opcode::LoadMem
          load_vreg(a, T0, emitter)
          load_vreg(b, T1, emitter)
          emitter.addu(T0, T0, T1)
          emitter.lui(T3, (MemoryMap::MIN_VALID_READ_PTR >> 16).to_i32)
          emitter.sltu(T3, T0, T3)
          null_lbl = "lmem_null_#{fn_idx}_#{pc}"
          done_lbl = "lmem_done_#{fn_idx}_#{pc}"
          emitter.bnez(T3, null_lbl)
          emitter.nop
          case subop
          when 0 then emitter.lb(T2, 0, T0)
          when 1 then emitter.lbu(T2, 0, T0)
          when 2 then emitter.lh(T2, 0, T0)
          when 3 then emitter.lhu(T2, 0, T0)
          else        emitter.lw(T2, 0, T0)
          end
          emitter.jump(done_lbl)
          emitter.label(null_lbl)
          emitter.move(T2, ZERO)
          emitter.label(done_lbl)
          store_vreg(dst, T2, emitter)
        when Opcode::StoreMem
          load_vreg(a, T0, emitter)
          load_vreg(b, T1, emitter)
          load_vreg(dst, T2, emitter)
          emitter.addu(T0, T0, T1)
          emitter.lui(T3, (MemoryMap::MIN_WRITABLE_PTR >> 16).to_i32)
          emitter.sltu(T3, T0, T3)
          skip_lbl = "smem_skip_#{fn_idx}_#{pc}"
          emitter.bnez(T3, skip_lbl)
          emitter.nop
          case subop
          when 0 then emitter.sb(T2, 0, T0)
          when 1 then emitter.sh(T2, 0, T0)
          else        emitter.sw(T2, 0, T0)
          end
          emitter.label(skip_lbl)
        when Opcode::Add
          case subop
          when AddSubOp::AddStr.value
            load_vreg(a, A0, emitter)
            load_vreg(b, A1, emitter)
            invalidate_vreg_cache!
            emitter.call("Citrine_StringConcat")
            store_vreg(dst, V0, emitter)
          when AddSubOp::AddImm8.value
            load_vreg(a, T0, emitter)
            emitter.addiu(T2, T0, instr.offset8.to_i32)
            store_vreg(dst, T2, emitter)
          else
            load_vreg(a, T0, emitter)
            load_vreg(b, T1, emitter)
            emitter.addu(T2, T0, T1)
            store_vreg(dst, T2, emitter)
          end
        when Opcode::Sub
          case subop
          when SubSubOp::NegI32.value
            load_vreg(a, T0, emitter)
            emitter.subu(T2, ZERO, T0)
            store_vreg(dst, T2, emitter)
          when SubSubOp::SubImm8.value
            load_vreg(a, T0, emitter)
            emitter.addiu(T2, T0, -instr.offset8.to_i32)
            store_vreg(dst, T2, emitter)
          else
            load_vreg(a, T0, emitter)
            load_vreg(b, T1, emitter)
            emitter.subu(T2, T0, T1)
            store_vreg(dst, T2, emitter)
          end
        when Opcode::Mul
          case subop
          when MulSubOp::MulHi.value
            load_vreg(a, T0, emitter)
            load_vreg(b, T1, emitter)
            emitter.mult(T0, T1)
            emitter.mfhi(T2)
            store_vreg(dst, T2, emitter)
          when MulSubOp::MuluHi.value
            load_vreg(a, T0, emitter)
            load_vreg(b, T1, emitter)
            emitter.multu(T0, T1)
            emitter.mfhi(T2)
            store_vreg(dst, T2, emitter)
          when MulSubOp::MulImm8.value
            load_vreg(a, T0, emitter)
            emitter.li(T1, instr.offset8.to_i32)
            emitter.mult(T0, T1)
            emitter.mflo(T2)
            store_vreg(dst, T2, emitter)
          else
            load_vreg(a, T0, emitter)
            load_vreg(b, T1, emitter)
            emitter.mult(T0, T1)
            emitter.mflo(T2)
            store_vreg(dst, T2, emitter)
          end
        when Opcode::DivMod
          @emitted_div_zero = true
          load_vreg(a, T0, emitter)
          load_vreg(b, T1, emitter)
          div_lbl = "div_ok_#{fn_idx}_#{pc}"
          emitter.bnez(T1, div_lbl)
          emitter.nop
          invalidate_vreg_cache!
          emitter.call("citrine_raise_div_zero")
          emitter.ori(T1, ZERO, 1)
          emitter.label(div_lbl)

          if subop == DivModSubOp::DivU32.value || subop == DivModSubOp::ModU32.value
            emitter.divu(T0, T1)
            if subop == DivModSubOp::DivU32.value
              emitter.mflo(T2)
            else
              emitter.mfhi(T2)
            end
          else
            not_neg1_lbl = "div_not_m1_#{fn_idx}_#{pc}"
            done_div_lbl = "div_done_#{fn_idx}_#{pc}"
            emitter.addiu(T4, T1, 1)
            emitter.bnez(T4, not_neg1_lbl)
            emitter.nop
            if subop == DivModSubOp::DivS32.value
              emitter.subu(T2, ZERO, T0)
            else
              emitter.move(T2, ZERO)
            end
            emitter.jump(done_div_lbl)

            emitter.label(not_neg1_lbl)
            emitter.div_s(T0, T1)
            emitter.mflo(T2)
            emitter.mfhi(T3)
            emitter.beqz(T3, "div_flr_ok_#{fn_idx}_#{pc}")
            emitter.nop
            emitter.xor_(T4, T0, T1)
            emitter.bgez(T4, "div_flr_ok_#{fn_idx}_#{pc}")
            emitter.nop
            emitter.addiu(T2, T2, -1)
            emitter.addu(T3, T3, T1)
            emitter.label("div_flr_ok_#{fn_idx}_#{pc}")
            if subop == DivModSubOp::ModS32.value
              emitter.move(T2, T3)
            end
            emitter.label(done_div_lbl)
          end
          store_vreg(dst, T2, emitter)
        when Opcode::Bitwise
          load_vreg(a, T0, emitter)
          load_vreg(b, T1, emitter)
          case subop
          when 0 then emitter.and_(T2, T0, T1)
          when 1 then emitter.or_(T2, T0, T1)
          when 2 then emitter.xor_(T2, T0, T1)
          when 3 then emitter.nor(T2, T0, T1)
          when 4
            emitter.nor(T2, T1, ZERO)
            emitter.and_(T2, T0, T2)
          when 5
            emitter.xor_(T2, T0, T1)
            emitter.nor(T2, T2, ZERO)
          else
            emitter.and_(T2, T0, T1)
          end
          store_vreg(dst, T2, emitter)
        when Opcode::Shift
          load_vreg(a, T0, emitter)
          load_vreg(b, T1, emitter)
          case subop
          when 0 then emitter.sllv(T2, T0, T1)
          when 1 then emitter.srlv(T2, T0, T1)
          when 2 then emitter.srav(T2, T0, T1)
          when 3
            emitter.andi(T1, T1, 31)
            emitter.sllv(T2, T0, T1)
            emitter.subu(T3, ZERO, T1)
            emitter.andi(T3, T3, 31)
            emitter.srlv(T3, T0, T3)
            emitter.or_(T2, T2, T3)
          when 4
            emitter.andi(T1, T1, 31)
            emitter.srlv(T2, T0, T1)
            emitter.subu(T3, ZERO, T1)
            emitter.andi(T3, T3, 31)
            emitter.sllv(T3, T0, T3)
            emitter.or_(T2, T2, T3)
          else
            emitter.sllv(T2, T0, T1)
          end
          store_vreg(dst, T2, emitter)
        when Opcode::Compare
          load_vreg(a, T0, emitter)
          load_vreg(b, T1, emitter)
          case subop
          when 0 # Eq
            cmp_eq_lbl = "cmp_eq_fast_#{fn_idx}_#{pc}"
            cmp_done_lbl = "cmp_eq_done_#{fn_idx}_#{pc}"
            invalidate_vreg_cache!
            emitter.beq(T0, T1, cmp_eq_lbl)
            emitter.nop
            emitter.lui(T2, (MemoryMap::SCRATCH_BASE >> 16).to_i32)
            emitter.sltu(T3, T0, T2)
            emitter.bnez(T3, "cmp_eq_fail_#{fn_idx}_#{pc}")
            emitter.nop
            emitter.sltu(T3, T1, T2)
            emitter.bnez(T3, "cmp_eq_fail_#{fn_idx}_#{pc}")
            emitter.nop
            emitter.move(A0, T0)
            emitter.move(A1, T1)
            emitter.call("Citrine_ValEq")
            emitter.move(T2, V0)
            emitter.jump(cmp_done_lbl)
            emitter.label("cmp_eq_fail_#{fn_idx}_#{pc}")
            emitter.move(T2, ZERO)
            emitter.jump(cmp_done_lbl)
            emitter.label(cmp_eq_lbl)
            emitter.ori(T2, ZERO, 1)
            emitter.label(cmp_done_lbl)
          when 1 # Ne
            cmp_ne_lbl = "cmp_ne_fast_#{fn_idx}_#{pc}"
            cmp_ne_done = "cmp_ne_done_#{fn_idx}_#{pc}"
            invalidate_vreg_cache!
            emitter.beq(T0, T1, cmp_ne_lbl)
            emitter.nop
            emitter.lui(T2, (MemoryMap::SCRATCH_BASE >> 16).to_i32)
            emitter.sltu(T3, T0, T2)
            emitter.bnez(T3, "cmp_ne_pass_#{fn_idx}_#{pc}")
            emitter.nop
            emitter.sltu(T3, T1, T2)
            emitter.bnez(T3, "cmp_ne_pass_#{fn_idx}_#{pc}")
            emitter.nop
            emitter.move(A0, T0)
            emitter.move(A1, T1)
            emitter.call("Citrine_ValEq")
            emitter.xori(T2, V0, 1)
            emitter.jump(cmp_ne_done)
            emitter.label("cmp_ne_pass_#{fn_idx}_#{pc}")
            emitter.ori(T2, ZERO, 1)
            emitter.jump(cmp_ne_done)
            emitter.label(cmp_ne_lbl)
            emitter.move(T2, ZERO)
            emitter.label(cmp_ne_done)
          when 2 then emitter.slt(T2, T0, T1)
          when 3
            emitter.slt(T2, T1, T0)
            emitter.xori(T2, T2, 1)
          when 4 then emitter.slt(T2, T1, T0)
          when 5
            emitter.slt(T2, T0, T1)
            emitter.xori(T2, T2, 1)
          when 6
            emitter.move(A0, T0)
            emitter.move(A1, T1)
            invalidate_vreg_cache!
            emitter.call("Citrine_StrCmp")
            emitter.move(T2, V0)
          when 7
            emitter.xor_(T2, T0, T1)
            emitter.sltiu(T2, T2, 1)
          else
            emitter.slt(T2, T0, T1)
          end
          store_vreg(dst, T2, emitter)
        when Opcode::Test
          load_vreg(a, T0, emitter)
          case subop
          when 0, 2, 5
            emitter.sltiu(T2, T0, 1)
          when 1, 3, 4
            emitter.sltu(T2, ZERO, T0)
          when 6
            load_vreg(b, A1, emitter)
            emitter.move(A0, T0)
            invalidate_vreg_cache!
            emitter.call("Citrine_TypeIsA")
            emitter.move(T2, V0)
          when 7
            load_vreg(b, T1, emitter)
            emitter.srlv(T2, T0, T1)
            emitter.andi(T2, T2, 1)
          else
            emitter.sltu(T2, ZERO, T0)
          end
          store_vreg(dst, T2, emitter)
        when Opcode::FloatAlu
          case subop
          when FloatAluSubOp::Fadd.value
            emitter.lwc1(F1, (a.to_i32 * 4), FP)
            emitter.lwc1(F2, (b.to_i32 * 4), FP)
            emitter.add_s(F0, F1, F2)
            store_freg(dst, F0, emitter)
          when FloatAluSubOp::Fsub.value
            emitter.lwc1(F1, (a.to_i32 * 4), FP)
            emitter.lwc1(F2, (b.to_i32 * 4), FP)
            emitter.sub_s(F0, F1, F2)
            emitter.mfc1(T0, F0)
            emitter.lui(T1, 0x7FFF)
            emitter.ori(T1, T1, 0xFFFF)
            emitter.and_(T2, T0, T1)
            fsub_nz = "fsub_nz_#{fn_idx}_#{pc}"
            emitter.bnez(T2, fsub_nz)
            emitter.nop
            emitter.move(T0, ZERO)
            emitter.label(fsub_nz)
            store_vreg(dst, T0, emitter)
          when FloatAluSubOp::Fmul.value
            emitter.lwc1(F1, (a.to_i32 * 4), FP)
            emitter.lwc1(F2, (b.to_i32 * 4), FP)
            emitter.mul_s(F0, F1, F2)
            store_freg(dst, F0, emitter)
          when FloatAluSubOp::Fdiv.value
            emitter.lwc1(F1, (a.to_i32 * 4), FP)
            load_vreg(b, T1, emitter)
            emitter.lui(T2, 0x7FFF)
            emitter.ori(T2, T2, 0xFFFF)
            emitter.and_(T3, T1, T2)
            fdiv_ok = "fdiv_ok_#{fn_idx}_#{pc}"
            emitter.bnez(T3, fdiv_ok)
            emitter.nop
            emitter.lui(T1, 0x3F80)
            emitter.label(fdiv_ok)
            emitter.mtc1(T1, F2)
            emitter.div_s_fpu(F0, F1, F2)
            store_freg(dst, F0, emitter)
          when FloatAluSubOp::Fneg.value
            emitter.lwc1(F1, (a.to_i32 * 4), FP)
            emitter.neg_s(F0, F1)
            store_freg(dst, F0, emitter)
          when FloatAluSubOp::Fabs.value
            emitter.lwc1(F1, (a.to_i32 * 4), FP)
            emitter.abs_s(F0, F1)
            store_freg(dst, F0, emitter)
          when FloatAluSubOp::Fsqrt.value
            emitter.lwc1(F1, (a.to_i32 * 4), FP)
            emitter.abs_s(F1, F1)
            emitter.sqrt_s(F0, F1)
            store_freg(dst, F0, emitter)
          when FloatAluSubOp::FcvtSW.value
            if b == 0_u8
              emitter.lwc1(F1, (a.to_i32 * 4), FP)
              emitter.cvt_w_s(F0, F1)
              emitter.mfc1(T0, F0)
              store_vreg(dst, T0, emitter)
            else
              load_vreg(a, T0, emitter)
              emitter.mtc1(T0, F1)
              emitter.cvt_s_w(F0, F1)
              emitter.mfc1(T0, F0)
              store_vreg(dst, T0, emitter)
            end
          else
            raise "Unhandled FloatAlu subop: #{subop}"
          end
        when Opcode::Jump
          invalidate_vreg_cache!
          case subop
          when JumpSubOp::JumpRel24.value
            target_pc = pc + 1 + instr.jump_offset24
            emitter.jump("fn_#{fn_idx}_pc_#{target_pc}")
          when JumpSubOp::JumpRel16.value
            target_pc = pc + 1 + instr.branch_offset.to_i32
            emitter.jump("fn_#{fn_idx}_pc_#{target_pc}")
          else
            emitter.lw(T0, (dst.to_i32 * 4), FP)
            emitter.sll(T0, T0, 3)
            emitter.la(T1, "citrine_func_table")
            emitter.addu(T0, T1, T0)
            emitter.jr(T0)
            emitter.nop
          end
        when Opcode::BranchZ
          target_pc = pc + 1 + instr.branch_offset.to_i32
          tgt_lbl = "fn_#{fn_idx}_pc_#{target_pc}"
          load_vreg(dst, T0, emitter)
          invalidate_vreg_cache!
          case subop
          when BranchZSubOp::Truthy.value, BranchZSubOp::Nonzero.value
            emitter.bnez(T0, tgt_lbl)
          when BranchZSubOp::Falsy.value, BranchZSubOp::Zero.value
            emitter.beqz(T0, tgt_lbl)
          when BranchZSubOp::Pos.value
            emitter.bgtz(T0, tgt_lbl)
          when BranchZSubOp::Neg.value
            emitter.bltz(T0, tgt_lbl)
          else
            emitter.bnez(T0, tgt_lbl)
          end
          emitter.nop
        when Opcode::BranchCmp
          target_pc = pc + 1 + instr.offset8.to_i32
          tgt_lbl = "fn_#{fn_idx}_pc_#{target_pc}"
          load_vreg(dst, T0, emitter)
          load_vreg(a, T1, emitter)
          invalidate_vreg_cache!
          case subop
          when 0 # Beq
            skip_beq = "bcmp_beq_skip_#{fn_idx}_#{pc}"
            emitter.beq(T0, T1, tgt_lbl)
            emitter.nop
            emitter.lui(T2, (MemoryMap::SCRATCH_BASE >> 16).to_i32)
            emitter.sltu(T3, T0, T2)
            emitter.bnez(T3, skip_beq)
            emitter.nop
            emitter.sltu(T3, T1, T2)
            emitter.bnez(T3, skip_beq)
            emitter.nop
            emitter.move(A0, T0)
            emitter.move(A1, T1)
            emitter.call("Citrine_ValEq")
            emitter.bnez(V0, tgt_lbl)
            emitter.nop
            emitter.label(skip_beq)
          when 1 # Bne
            skip_bne = "bcmp_bne_skip_#{fn_idx}_#{pc}"
            emitter.beq(T0, T1, skip_bne)
            emitter.nop
            emitter.lui(T2, (MemoryMap::SCRATCH_BASE >> 16).to_i32)
            emitter.sltu(T3, T0, T2)
            emitter.bnez(T3, tgt_lbl)
            emitter.nop
            emitter.sltu(T3, T1, T2)
            emitter.bnez(T3, tgt_lbl)
            emitter.nop
            emitter.move(A0, T0)
            emitter.move(A1, T1)
            emitter.call("Citrine_ValEq")
            emitter.beqz(V0, tgt_lbl)
            emitter.nop
            emitter.label(skip_bne)
          when 2
            emitter.slt(T2, T0, T1)
            emitter.bnez(T2, tgt_lbl)
            emitter.nop
          when 3
            emitter.slt(T2, T1, T0)
            emitter.beqz(T2, tgt_lbl)
            emitter.nop
          when 4
            emitter.slt(T2, T1, T0)
            emitter.bnez(T2, tgt_lbl)
            emitter.nop
          when 5
            emitter.slt(T2, T0, T1)
            emitter.beqz(T2, tgt_lbl)
            emitter.nop
          else
            emitter.beq(T0, T1, tgt_lbl)
            emitter.nop
          end
        when Opcode::Call
          invalidate_vreg_cache!
          if subop == CallSubOp::Indirect.value || subop == CallSubOp::TailcallIndirect.value
            emitter.lw(T4, (a.to_i32 * 4), FP)
            caller_bytes = ((Math.max(fn.num_regs.to_i32, 1) * 4) + 15) & ~15
            emitter.addiu(SP, SP, -32)
            emitter.sw(RA, 28, SP)
            emitter.sw(FP, 24, SP)
            emitter.sw(T4, 20, SP)
            emitter.li(A0, caller_bytes)
            emitter.li(A1, 256)
            emitter.bltz(T4, "icall_fb_sz_#{fn_idx}_#{pc}")
            emitter.nop
            emitter.sltiu(T5, T4, @fns.size)
            emitter.beqz(T5, "icall_fb_sz_#{fn_idx}_#{pc}")
            emitter.nop
            emitter.la(T5, "citrine_func_frame_bytes")
            emitter.sll(T6, T4, 2)
            emitter.addu(T5, T5, T6)
            emitter.lw(A1, 0, T5)
            emitter.label("icall_fb_sz_#{fn_idx}_#{pc}")
            emitter.call("Citrine_FrameAdvance")
            b.to_i32.times do |i|
              arg_src = (dst.to_i32 + 1 + i) * 4
              emitter.lw(T0, arg_src, FP)
              emitter.sw(T0, (i * 4), V1)
            end
            emitter.lw(T4, 20, SP)
            emitter.sll(T4, T4, 3)
            emitter.la(T5, "citrine_func_table")
            emitter.addu(T9, T5, T4)
            emitter.move(FP, V1)
            emitter.jalr(T9)
            emitter.nop
            emitter.lw(FP, 24, SP)
            emitter.li(A0, caller_bytes)
            emitter.call("Citrine_FrameRetreat")
            emitter.lw(RA, 28, SP)
            emitter.addiu(SP, SP, 32)
            store_vreg(dst, V0, emitter)
          else
            target_fn = instr.imm16.to_i32
            target_meta = (target_fn >= 0 && target_fn < @fns.size) ? @fns[target_fn] : nil
            target_argc = target_meta ? target_meta.argc.to_i32 : 0
            callee_regs = target_meta ? Math.max(target_meta.num_regs.to_i32, target_argc + 4) : 16
            caller_bytes = ((Math.max(fn.num_regs.to_i32, 1) * 4) + 15) & ~15
            callee_bytes = ((callee_regs * 4) + 15) & ~15

            emitter.addiu(SP, SP, -32)
            emitter.sw(RA, 28, SP)
            emitter.sw(FP, 24, SP)

            emitter.li(A0, caller_bytes)
            emitter.li(A1, callee_bytes)
            emitter.call("Citrine_FrameAdvance")

            target_argc.times do |i|
              arg_src = (dst.to_i32 + 1 + i) * 4
              emitter.lw(T0, arg_src, FP)
              emitter.sw(T0, (i * 4), V1)
            end

            emitter.move(FP, V1)
            emitter.jal("fn_#{target_fn}")
            emitter.nop

            emitter.lw(FP, 24, SP)
            emitter.li(A0, caller_bytes)
            emitter.call("Citrine_FrameRetreat")
            emitter.lw(RA, 28, SP)
            emitter.addiu(SP, SP, 32)
            store_vreg(dst, V0, emitter)
          end
        when Opcode::Return
          if subop == ReturnSubOp::Nil.value || subop == ReturnSubOp::Void.value
            emitter.move(V0, ZERO)
          else
            load_vreg(dst, V0, emitter)
          end
          invalidate_vreg_cache!
          emitter.lw(RA, 28, SP)
          emitter.addiu(SP, SP, 32)
          emitter.jr(RA)
          emitter.nop
        when Opcode::CallNative
          emit_native_call(fn_idx, pc, instr, emitter)
        when Opcode::Vec2Math
          emit_vec2_math(fn_idx, pc, subop, dst.to_i32, a.to_i32, b.to_i32, emitter)
        when Opcode::Vec2Prop
          emit_vec2_prop(fn_idx, pc, subop, dst.to_i32, a.to_i32, b.to_i32, emitter)
        when Opcode::ColorOp
          emit_color_op(subop, dst.to_i32, a.to_i32, b.to_i32, emitter)
        when Opcode::SimdMmi
          load_vreg(a, T0, emitter)
          load_vreg(b, T1, emitter)
          case subop
          when 2 then emitter.subu(T2, T0, T1)
          else        emitter.addu(T2, T0, T1)
          end
          store_vreg(dst, T2, emitter)
        when Opcode::Collection
          case subop
          when 0 # ArrayGet
            load_vreg(a, A0, emitter)
            load_vreg(b, A1, emitter)
            invalidate_vreg_cache!
            emitter.call("Citrine_ArrayGet")
            store_vreg(dst, V0, emitter)
          when 1 # ArraySet
            load_vreg(dst, A0, emitter)
            load_vreg(a, A1, emitter)
            load_vreg(b, A2, emitter)
            invalidate_vreg_cache!
            emitter.call("Citrine_ArraySet")
          when 2 # ArrayLen
            load_vreg(a, A0, emitter)
            invalidate_vreg_cache!
            emitter.call("Citrine_ArraySize")
            store_vreg(dst, V0, emitter)
          when 3 # ArrayPush
            load_vreg(dst, A0, emitter)
            load_vreg(a, A1, emitter)
            invalidate_vreg_cache!
            emitter.call("Citrine_ArrayPush")
          when 4 # ArrayPop
            load_vreg(a, A0, emitter)
            invalidate_vreg_cache!
            emitter.call("Citrine_ArrayPop")
            store_vreg(dst, V0, emitter)
          when 5 # FieldGet
            load_vreg(a, A0, emitter)
            emitter.ori(A1, ZERO, b.to_i32)
            invalidate_vreg_cache!
            emitter.call("Citrine_ObjectGetField")
            store_vreg(dst, V0, emitter)
          when 6 # FieldSet
            load_vreg(dst, A0, emitter)
            emitter.ori(A1, ZERO, a.to_i32)
            load_vreg(b, A2, emitter)
            invalidate_vreg_cache!
            emitter.call("Citrine_ObjectSetField")
          else
            store_vreg_zero(dst, emitter)
          end
        when Opcode::FiberOp
          invalidate_vreg_cache!
          case subop
          when 0 # Spawn
            fib_fn = instr.imm16.to_i32
            fib_argc = (fib_fn >= 0 && fib_fn < @fns.size) ? @fns[fib_fn].argc.to_i32 : 1
            tagged_fib_fn = @overlay_mode ? (fib_fn | MemoryMap::OVERLAY_FN_TAG_BIT.to_i32) : fib_fn
            emitter.li(A0, tagged_fib_fn)
            if fib_argc <= 1
              emitter.lw(A1, ((dst.to_i32 + 1) * 4), FP)
            else
              emitter.addiu(A1, FP, ((dst.to_i32 + 1) * 4))
            end
            emitter.li(A2, fib_argc)
            emitter.call("Citrine_FiberSpawn")
            store_vreg(dst, V0, emitter)
          when 1, 2, 6 # Yield, Resume, Sleep
            emitter.call("Citrine_FiberYield")
          when 3 # Status
            emitter.ori(V0, ZERO, 1)
            store_vreg(dst, V0, emitter)
          when 4 # Kill
            emitter.nop
          when 5 # Id
            emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
            emitter.lw(V0, MemoryMap::SPRAM_CURRENT_FIBER, T0)
            emitter.addiu(V0, V0, 1)
            store_vreg(dst, V0, emitter)
          else
            emitter.nop
          end
        when Opcode::ChannelOp
          case subop
          when 0 # Create
            load_vreg(a, A0, emitter)
            invalidate_vreg_cache!
            emitter.call("Citrine_ChannelNew")
            store_vreg(dst, V0, emitter)
          when 1 # Send
            load_vreg(a, A0, emitter)
            load_vreg(b, A1, emitter)
            invalidate_vreg_cache!
            emitter.call("Citrine_ChannelSend")
            store_vreg(dst, V0, emitter)
          when 2 # Recv
            load_vreg(a, A0, emitter)
            invalidate_vreg_cache!
            emitter.call("Citrine_ChannelRecv")
            store_vreg(dst, V0, emitter)
          when 3 # TryRecv
            load_vreg(a, A0, emitter)
            invalidate_vreg_cache!
            emitter.call("Citrine_ChannelTryRecv")
            store_vreg(dst, V0, emitter)
          when 4 # Count
            load_vreg(a, T0, emitter)
            emitter.beqz(T0, "chop_cnt_z_#{fn_idx}_#{pc}")
            emitter.nop
            emitter.lw(V0, 8, T0)
            emitter.jump("chop_cnt_d_#{fn_idx}_#{pc}")
            emitter.label("chop_cnt_z_#{fn_idx}_#{pc}")
            emitter.move(V0, ZERO)
            emitter.label("chop_cnt_d_#{fn_idx}_#{pc}")
            store_vreg(dst, V0, emitter)
          when 5 # Capacity
            load_vreg(a, T0, emitter)
            emitter.beqz(T0, "chop_cap_z_#{fn_idx}_#{pc}")
            emitter.nop
            emitter.lw(V0, 12, T0)
            emitter.jump("chop_cap_d_#{fn_idx}_#{pc}")
            emitter.label("chop_cap_z_#{fn_idx}_#{pc}")
            emitter.move(V0, ZERO)
            emitter.label("chop_cap_d_#{fn_idx}_#{pc}")
            store_vreg(dst, V0, emitter)
          else
            emitter.nop
          end
        when Opcode::Ps2Hw
          invalidate_vreg_cache!
          case subop
          when 2 then emitter.call("dma02_wait")
          when 3 then emitter.vsync_wait("ps2hw_#{fn_idx}_#{pc}")
          else        emitter.nop
          end
        when Opcode::InlineAsm
          invalidate_vreg_cache!
          const_idx = instr.imm16.to_i32
          if const_idx >= 0 && const_idx < @constants.size
            emitter.emit(@constants[const_idx].u32_val)
          end
          if dst > 0_u8
            store_vreg(dst, V0, emitter)
          end
        when Opcode::LoopDecBr
          target_pc = pc + 1 + instr.branch_offset.to_i32
          tgt_lbl = "fn_#{fn_idx}_pc_#{target_pc}"
          load_vreg(dst, T0, emitter)
          invalidate_vreg_cache!
          case subop
          when LoopDecBrSubOp::DecBrNz.value
            emitter.addiu(T0, T0, -1)
            emitter.sw(T0, (dst.to_i32 * 4), FP)
            emitter.bnez(T0, tgt_lbl)
            emitter.nop
          when LoopDecBrSubOp::DecBrGez.value
            emitter.addiu(T0, T0, -1)
            emitter.sw(T0, (dst.to_i32 * 4), FP)
            emitter.bgez(T0, tgt_lbl)
            emitter.nop
          when LoopDecBrSubOp::IncBrLt.value
            emitter.addiu(T0, T0, 1)
            emitter.sw(T0, (dst.to_i32 * 4), FP)
            emitter.bgtz(T0, tgt_lbl)
            emitter.nop
          else
            emitter.addiu(T0, T0, -1)
            emitter.sw(T0, (dst.to_i32 * 4), FP)
            emitter.bnez(T0, tgt_lbl)
            emitter.nop
          end
        when Opcode::FusedMadd
          case subop
          when FusedMaddSubOp::MaddI32.value
            load_vreg(a, T0, emitter)
            load_vreg(b, T1, emitter)
            load_vreg(dst, T3, emitter)
            emitter.mult(T0, T1)
            emitter.mflo(T2)
            emitter.addu(T2, T3, T2)
            store_vreg(dst, T2, emitter)
          when FusedMaddSubOp::MsubI32.value
            load_vreg(a, T0, emitter)
            load_vreg(b, T1, emitter)
            load_vreg(dst, T3, emitter)
            emitter.mult(T0, T1)
            emitter.mflo(T2)
            emitter.subu(T2, T3, T2)
            store_vreg(dst, T2, emitter)
          when FusedMaddSubOp::MaddF32.value
            emitter.lwc1(F1, (a.to_i32 * 4), FP)
            emitter.lwc1(F2, (b.to_i32 * 4), FP)
            emitter.lwc1(F3, (dst.to_i32 * 4), FP)
            emitter.mul_s(F0, F1, F2)
            emitter.add_s(F0, F3, F0)
            store_freg(dst, F0, emitter)
          when FusedMaddSubOp::MsubF32.value
            emitter.lwc1(F1, (a.to_i32 * 4), FP)
            emitter.lwc1(F2, (b.to_i32 * 4), FP)
            emitter.lwc1(F3, (dst.to_i32 * 4), FP)
            emitter.mul_s(F0, F1, F2)
            emitter.sub_s(F0, F3, F0)
            store_freg(dst, F0, emitter)
          when FusedMaddSubOp::DotProductVec2.value
            load_vreg(a, T0, emitter)
            load_vreg(b, T1, emitter)
            emitter.beqz(T0, "dot_zero_#{fn_idx}_#{pc}")
            emitter.nop
            emitter.beqz(T1, "dot_zero_#{fn_idx}_#{pc}")
            emitter.nop
            emitter.lwc1(F1, 0, T0)
            emitter.lwc1(F2, 0, T1)
            emitter.mul_s(F0, F1, F2)
            emitter.lwc1(F3, 4, T0)
            emitter.lwc1(F4, 4, T1)
            emitter.mul_s(F3, F3, F4)
            emitter.add_s(F0, F0, F3)
            emitter.swc1(F0, (dst.to_i32 * 4), FP)
            emitter.jump("dot_done_#{fn_idx}_#{pc}")
            emitter.label("dot_zero_#{fn_idx}_#{pc}")
            emitter.sw(ZERO, (dst.to_i32 * 4), FP)
            emitter.label("dot_done_#{fn_idx}_#{pc}")
            evict_vreg(dst)
          else
            raise "Unhandled FusedMadd subop: #{subop}"
          end
        else
          raise "Unhandled opcode in MipsCompiler: #{op} (subop=#{subop})"
        end
      end

      private def emit_vec2_math(fn_idx : Int32, pc : Int32, subop : UInt8, dst : Int32, a : Int32, b : Int32, emitter : MipsEmitter)
        case subop
        when Vec2MathSubOp::New.value
          invalidate_vreg_cache!
          emitter.ori(A0, ZERO, TypeKind::Vector2.value.to_i32)
          emitter.ori(A1, ZERO, 2)
          emitter.ori(A2, ZERO, 1)
          emitter.call("Citrine_ObjectNew")
          emitter.lw(T0, (a * 4), FP)
          emitter.lw(T1, (b * 4), FP)
          emitter.sw(T0, 0, V0)
          emitter.sw(T1, 4, V0)
          store_vreg(dst.to_u8, V0, emitter)
        when Vec2MathSubOp::Dot.value
          load_vreg(a.to_u8, T0, emitter)
          load_vreg(b.to_u8, T1, emitter)
          emitter.beqz(T0, "v2dot_z_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.beqz(T1, "v2dot_z_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.lwc1(F1, 0, T0)
          emitter.lwc1(F2, 0, T1)
          emitter.mul_s(F0, F1, F2)
          emitter.lwc1(F3, 4, T0)
          emitter.lwc1(F4, 4, T1)
          emitter.mul_s(F3, F3, F4)
          emitter.add_s(F0, F0, F3)
          emitter.swc1(F0, (dst * 4), FP)
          emitter.jump("v2dot_d_#{fn_idx}_#{pc}")
          emitter.label("v2dot_z_#{fn_idx}_#{pc}")
          emitter.sw(ZERO, (dst * 4), FP)
          emitter.label("v2dot_d_#{fn_idx}_#{pc}")
          evict_vreg(dst.to_u8)
        when Vec2MathSubOp::Cross.value
          load_vreg(a.to_u8, T0, emitter)
          load_vreg(b.to_u8, T1, emitter)
          emitter.beqz(T0, "v2crs_z_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.beqz(T1, "v2crs_z_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.lwc1(F1, 0, T0)
          emitter.lwc1(F2, 4, T1)
          emitter.mul_s(F0, F1, F2)
          emitter.lwc1(F3, 4, T0)
          emitter.lwc1(F4, 0, T1)
          emitter.mul_s(F3, F3, F4)
          emitter.sub_s(F0, F0, F3)
          emitter.swc1(F0, (dst * 4), FP)
          emitter.jump("v2crs_d_#{fn_idx}_#{pc}")
          emitter.label("v2crs_z_#{fn_idx}_#{pc}")
          emitter.sw(ZERO, (dst * 4), FP)
          emitter.label("v2crs_d_#{fn_idx}_#{pc}")
          evict_vreg(dst.to_u8)
        else
          invalidate_vreg_cache!
          emitter.ori(A0, ZERO, TypeKind::Vector2.value.to_i32)
          emitter.ori(A1, ZERO, 2)
          emitter.ori(A2, ZERO, 1)
          emitter.call("Citrine_ObjectNew")
          emitter.lw(T0, (a * 4), FP)
          emitter.lw(T1, (b * 4), FP)
          emitter.beqz(T0, "v2op_d_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.lwc1(F1, 0, T0)
          emitter.lwc1(F2, 4, T0)
          if subop == Vec2MathSubOp::Scale.value
            emitter.lwc1(F3, (b * 4), FP)
            emitter.mul_s(F0, F1, F3)
            emitter.mul_s(F4, F2, F3)
          else
            emitter.beqz(T1, "v2op_d_#{fn_idx}_#{pc}")
            emitter.nop
            emitter.lwc1(F3, 0, T1)
            emitter.lwc1(F5, 4, T1)
            case subop
            when Vec2MathSubOp::Add.value
              emitter.add_s(F0, F1, F3)
              emitter.add_s(F4, F2, F5)
            when Vec2MathSubOp::Sub.value
              emitter.sub_s(F0, F1, F3)
              emitter.sub_s(F4, F2, F5)
            when Vec2MathSubOp::Mul.value
              emitter.mul_s(F0, F1, F3)
              emitter.mul_s(F4, F2, F5)
            else
              emitter.div_s_fpu(F0, F1, F3)
              emitter.div_s_fpu(F4, F2, F5)
            end
          end
          emitter.swc1(F0, 0, V0)
          emitter.swc1(F4, 4, V0)
          emitter.label("v2op_d_#{fn_idx}_#{pc}")
          store_vreg(dst.to_u8, V0, emitter)
        end
      end

      private def emit_vec2_prop(fn_idx : Int32, pc : Int32, subop : UInt8, dst : Int32, a : Int32, b : Int32, emitter : MipsEmitter)
        case subop
        when Vec2PropSubOp::GetX.value
          load_vreg(a.to_u8, A0, emitter)
          emitter.move(A1, ZERO)
          invalidate_vreg_cache!
          emitter.call("Citrine_ObjectGetField")
          store_vreg(dst.to_u8, V0, emitter)
        when Vec2PropSubOp::GetY.value
          load_vreg(a.to_u8, A0, emitter)
          emitter.ori(A1, ZERO, 1)
          invalidate_vreg_cache!
          emitter.call("Citrine_ObjectGetField")
          store_vreg(dst.to_u8, V0, emitter)
        when Vec2PropSubOp::SetX.value
          load_vreg(dst.to_u8, A0, emitter)
          emitter.move(A1, ZERO)
          load_vreg(a.to_u8, A2, emitter)
          invalidate_vreg_cache!
          emitter.call("Citrine_ObjectSetField")
        when Vec2PropSubOp::SetY.value
          load_vreg(dst.to_u8, A0, emitter)
          emitter.ori(A1, ZERO, 1)
          load_vreg(a.to_u8, A2, emitter)
          invalidate_vreg_cache!
          emitter.call("Citrine_ObjectSetField")
        when Vec2PropSubOp::Len.value
          load_vreg(a.to_u8, T0, emitter)
          emitter.beqz(T0, "v2len_z_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.lwc1(F1, 0, T0)
          emitter.lwc1(F2, 4, T0)
          emitter.mul_s(F1, F1, F1)
          emitter.mul_s(F2, F2, F2)
          emitter.add_s(F1, F1, F2)
          emitter.sqrt_s(F0, F1)
          emitter.swc1(F0, (dst * 4), FP)
          emitter.jump("v2len_d_#{fn_idx}_#{pc}")
          emitter.label("v2len_z_#{fn_idx}_#{pc}")
          emitter.sw(ZERO, (dst * 4), FP)
          emitter.label("v2len_d_#{fn_idx}_#{pc}")
          evict_vreg(dst.to_u8)
        when Vec2PropSubOp::LenSq.value
          load_vreg(a.to_u8, T0, emitter)
          emitter.beqz(T0, "v2lsq_z_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.lwc1(F1, 0, T0)
          emitter.lwc1(F2, 4, T0)
          emitter.mul_s(F1, F1, F1)
          emitter.mul_s(F2, F2, F2)
          emitter.add_s(F0, F1, F2)
          emitter.swc1(F0, (dst * 4), FP)
          emitter.jump("v2lsq_d_#{fn_idx}_#{pc}")
          emitter.label("v2lsq_z_#{fn_idx}_#{pc}")
          emitter.sw(ZERO, (dst * 4), FP)
          emitter.label("v2lsq_d_#{fn_idx}_#{pc}")
          evict_vreg(dst.to_u8)
        else
          store_vreg_zero(dst.to_u8, emitter)
        end
      end

      private def emit_color_op(subop : UInt8, dst : Int32, a : Int32, b : Int32, emitter : MipsEmitter)
        load_vreg(a.to_u8, T0, emitter)
        emitter.andi(T0, T0, 0xFF)
        load_vreg(b.to_u8, T1, emitter)
        emitter.andi(T1, T1, 0xFF)
        emitter.sll(T1, T1, 8)
        emitter.or_(T0, T0, T1)
        emitter.lui(T2, 0xFF00)
        emitter.or_(T0, T0, T2)
        store_vreg(dst.to_u8, T0, emitter)
      end

      private def emit_native_call(
        fn_idx : Int32,
        pc : Int32,
        instr : Instruction,
        emitter : MipsEmitter,
      )
        dst = instr.dst.to_i32
        base = instr.a.to_i32
        raw_id = (instr.b > 0 ? instr.b.to_u16 : (instr.imm16 & 0xFF_u16))
        nid = NativeId.from_value?(raw_id)

        if nid
          if spec = NATIVE_ABI_TABLE[nid]?
            emit_c_abi_call(spec, dst, base, emitter)
            return
          end
          if emit_special_native_call(nid, dst, base, fn_idx, pc, emitter)
            return
          end
        end

        store_vreg_zero(dst.to_u8, emitter)
      end
    end
  end
end

require "./mips_compiler/native_dispatch"
require "./mips_compiler/c_abi_dispatch"
