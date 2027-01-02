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
      @emitted_div_s32 : Bool = false
      @emitted_mod_s32 : Bool = false
      @emitted_div_u32 : Bool = false
      @emitted_mod_u32 : Bool = false
      @emitted_tdiv_s32 : Bool = false
      @emitted_trem_s32 : Bool = false
      @emitted_fast_val_eq : Bool = false
      @emitted_bss_store_chk : Bool = false
      @needed_fcall_stubs : Set(Int32) = Set(Int32).new
      @needed_c_import_stubs : Set(Int32) = Set(Int32).new
      @needed_ptr_check_stubs : Set(Int32) = Set(Int32).new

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

      private def load_vreg_nocache(vreg : UInt8, phys_dst : Int32, emitter : MipsEmitter)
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
      end

      private def peek_vreg_or_load(vreg : UInt8, fallback_phys : Int32, emitter : MipsEmitter) : Int32
        return ZERO if @zero_vregs.includes?(vreg)
        vi = vreg.to_i32
        3.times do |i|
          return CACHE_PHYS_REGS[i] if @cached_vregs[i] == vi
        end
        emitter.lw(fallback_phys, (vi * 4), FP)
        fallback_phys
      end

      private def load_vreg_src(vreg : UInt8, emitter : MipsEmitter, pin : Int32 = -1) : Int32
        return ZERO if @zero_vregs.includes?(vreg)
        vi = vreg.to_i32
        3.times do |i|
          return CACHE_PHYS_REGS[i] if @cached_vregs[i] == vi
        end
        slot = @cache_slot_cursor
        if CACHE_PHYS_REGS[slot] == pin
          slot = (slot + 1) % 3
        end
        @cache_slot_cursor = (slot + 1) % 3
        c_phys = CACHE_PHYS_REGS[slot]
        emitter.lw(c_phys, (vi * 4), FP)
        @cached_vregs[slot] = vi
        c_phys
      end

      private def prepare_vreg_write_reg(vreg : UInt8) : Int32
        vi = vreg.to_i32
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
        @cached_vregs[slot] = vi
        CACHE_PHYS_REGS[slot]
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
        @emitted_div_s32 = false
        @emitted_mod_s32 = false
        @emitted_div_u32 = false
        @emitted_mod_u32 = false
        @emitted_tdiv_s32 = false
        @emitted_trem_s32 = false
        @emitted_fast_val_eq = false
        @emitted_bss_store_chk = false
        @needed_fcall_stubs.clear
        @needed_c_import_stubs.clear
        @needed_ptr_check_stubs.clear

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

        if @emitted_div_s32 && !emitter.labels.has_key?("citrine_div_s32")
          emitter.label("citrine_div_s32")
          emitter.beqz(A1, "citrine_raise_div_zero")
          emitter.addiu(T4, A1, 1)
          emitter.bnez(T4, "cdivs_not_m1")
          emitter.nop
          emitter.jr(RA)
          emitter.subu(V0, ZERO, A0)
          emitter.label("cdivs_not_m1")
          emitter.div_s(A0, A1)
          emitter.mflo(V0)
          emitter.mfhi(T3)
          emitter.beqz(T3, "cdivs_ok")
          emitter.xor_(T4, A0, A1)
          emitter.bgez(T4, "cdivs_ok")
          emitter.nop
          emitter.addiu(V0, V0, -1)
          emitter.label("cdivs_ok")
          emitter.jr(RA)
          emitter.nop
        end

        if @emitted_mod_s32 && !emitter.labels.has_key?("citrine_mod_s32")
          emitter.label("citrine_mod_s32")
          emitter.beqz(A1, "citrine_raise_div_zero")
          emitter.addiu(T4, A1, 1)
          emitter.bnez(T4, "cmods_not_m1")
          emitter.nop
          emitter.jr(RA)
          emitter.move(V0, ZERO)
          emitter.label("cmods_not_m1")
          emitter.div_s(A0, A1)
          emitter.mfhi(V0)
          emitter.beqz(V0, "cmods_ok")
          emitter.xor_(T4, A0, A1)
          emitter.bgez(T4, "cmods_ok")
          emitter.nop
          emitter.addu(V0, V0, A1)
          emitter.label("cmods_ok")
          emitter.jr(RA)
          emitter.nop
        end

        if @emitted_div_u32 && !emitter.labels.has_key?("citrine_div_u32")
          emitter.label("citrine_div_u32")
          emitter.beqz(A1, "citrine_raise_div_zero")
          emitter.nop
          emitter.divu(A0, A1)
          emitter.mflo(V0)
          emitter.jr(RA)
          emitter.nop
        end

        if @emitted_mod_u32 && !emitter.labels.has_key?("citrine_mod_u32")
          emitter.label("citrine_mod_u32")
          emitter.beqz(A1, "citrine_raise_div_zero")
          emitter.nop
          emitter.divu(A0, A1)
          emitter.mfhi(V0)
          emitter.jr(RA)
          emitter.nop
        end

        if @emitted_tdiv_s32 && !emitter.labels.has_key?("citrine_tdiv_s32")
          emitter.label("citrine_tdiv_s32")
          emitter.beqz(A1, "citrine_raise_div_zero")
          emitter.addiu(T4, A1, 1)
          emitter.bnez(T4, "ctdivs_not_m1")
          emitter.nop
          emitter.jr(RA)
          emitter.subu(V0, ZERO, A0)
          emitter.label("ctdivs_not_m1")
          emitter.div_s(A0, A1)
          emitter.mflo(V0)
          emitter.jr(RA)
          emitter.nop
        end

        if @emitted_trem_s32 && !emitter.labels.has_key?("citrine_trem_s32")
          emitter.label("citrine_trem_s32")
          emitter.beqz(A1, "citrine_raise_div_zero")
          emitter.addiu(T4, A1, 1)
          emitter.bnez(T4, "ctrems_not_m1")
          emitter.nop
          emitter.jr(RA)
          emitter.move(V0, ZERO)
          emitter.label("ctrems_not_m1")
          emitter.div_s(A0, A1)
          emitter.mfhi(V0)
          emitter.jr(RA)
          emitter.nop
        end

        if @emitted_fast_val_eq && !emitter.labels.has_key?("citrine_fast_val_eq")
          emitter.label("citrine_fast_val_eq")
          emitter.beq(A0, A1, "cfve_true")
          emitter.ori(V0, ZERO, 1)
          emitter.lui(T2, (MemoryMap::SCRATCH_BASE >> 16).to_i32)
          emitter.sltu(T3, A0, T2)
          emitter.bnez(T3, "cfve_false")
          emitter.nop
          emitter.sltu(T3, A1, T2)
          emitter.bnez(T3, "cfve_false")
          emitter.nop
          emitter.jump("Citrine_ValEq")
          emitter.label("cfve_false")
          emitter.move(V0, ZERO)
          emitter.label("cfve_true")
          emitter.jr(RA)
          emitter.nop
        end

        if @emitted_bss_store_chk && !emitter.labels.has_key?("citrine_bss_store")
          emitter.label("citrine_bss_store")
          emitter.lui(T3, (MemoryMap::SCRATCH_LIMIT >> 16).to_i32)
          emitter.sltu(T4, A0, T3)
          emitter.beqz(T4, "cbss_do_sw")
          emitter.move(V0, A0)
          emitter.lui(T3, (MemoryMap::SCRATCH_BASE >> 16).to_i32)
          emitter.sltu(T4, A0, T3)
          emitter.bnez(T4, "cbss_do_sw")
          emitter.nop
          emitter.addiu(SP, SP, -16)
          emitter.sw(RA, 12, SP)
          emitter.sw(T0, 8, SP)
          emitter.call("Citrine_PromoteScratchIfNeeded")
          emitter.lw(T0, 8, SP)
          emitter.lw(RA, 12, SP)
          emitter.addiu(SP, SP, 16)
          emitter.label("cbss_do_sw")
          emitter.jr(RA)
          emitter.sw(V0, 0, T0)
        end

        unless @needed_ptr_check_stubs.empty?
          @needed_ptr_check_stubs.to_a.sort!.each do |op_code|
            emit_checked_pointer_stub(op_code, emitter)
          end
        end

        unless @needed_fcall_stubs.empty?
          needed_fcall_argcs = Set(Int32).new
          @needed_fcall_stubs.to_a.sort!.each do |target_fn|
            fcall_lbl = "fcall_#{target_fn}"
            next if emitter.labels.has_key?(fcall_lbl)
            target_meta = (target_fn >= 0 && target_fn < @fns.size) ? @fns[target_fn] : nil
            target_argc = target_meta ? target_meta.argc.to_i32 : 0
            callee_regs = target_meta ? Math.max(target_meta.num_regs.to_i32, target_argc + 4) : 16
            callee_bytes = ((callee_regs * 4) + 15) & ~15
            needed_fcall_argcs << target_argc

            emitter.label(fcall_lbl)
            emitter.la(T9, "fn_#{target_fn}")
            if callee_bytes <= 0xFFFF
              emitter.j("citrine_fcall_a#{target_argc}")
              emitter.ori(A2, ZERO, callee_bytes)
            else
              emitter.li(A2, callee_bytes)
              emitter.jump("citrine_fcall_a#{target_argc}")
            end
          end

          needed_fcall_argcs.to_a.sort!.each do |target_argc|
            disp_lbl = "citrine_fcall_a#{target_argc}"
            next if emitter.labels.has_key?(disp_lbl)
            emitter.label(disp_lbl)
            emitter.addiu(SP, SP, -32)
            emitter.sw(RA, 28, SP)
            emitter.sw(FP, 24, SP)
            emitter.sw(A0, 20, SP)
            emitter.sw(T9, 12, SP)
            emitter.sw(A1, 16, SP) if target_argc > 0
            emitter.move(A1, A2)
            emitter.call("Citrine_FrameAdvance")

            if target_argc > 0
              emitter.lw(T1, 16, SP)
              target_argc.times do |i|
                emitter.lw(T0, i * 4, T1)
                emitter.sw(T0, i * 4, V1)
              end
            end

            emitter.lw(T9, 12, SP)
            emitter.move(FP, V1)
            emitter.jalr(T9)
            emitter.nop

            emitter.lw(FP, 24, SP)
            emitter.lw(A0, 20, SP)
            emitter.call("Citrine_FrameRetreat")
            emitter.lw(RA, 28, SP)
            emitter.jr(RA)
            emitter.addiu(SP, SP, 32)
          end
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
          plan = @c_link_plan
          prof.c_exports.each do |exp|
            next if plan && plan.active? && !plan.referenced_exports.includes?(exp.c_symbol)
            worklist << exp.fn_idx if exp.fn_idx >= 0 && exp.fn_idx < @fns.size
          end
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

        pc = 0
        while pc < max_pc
          if targets.includes?(pc)
            invalidate_vreg_cache!
            emitter.label("fn_#{fn_idx}_pc_#{pc}")
          end

          consumed = try_emit_fused_peephole(pc, instr_slice, max_pc, targets, emitter)
          if consumed > 0
            pc += consumed
          else
            instr = Instruction.new(instr_slice[pc])
            emit_instruction(fn_idx, pc, instr, fn, emitter, rodata)
            pc += 1
          end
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

      private def decode_signed_load_imm16(ins : Instruction) : Int32?
        return nil unless ins.opcode == Opcode::LoadImm && ins.subop == LoadImmSubOp::Int16.value
        rv = ins.imm16.to_i32
        rv >= 0x8000 ? rv - 0x10000 : rv
      end

      private def raw_native_id(ins : Instruction) : UInt16
        ins.b > 0 ? ins.b.to_u16 : (ins.imm16 & 0xFF_u16)
      end

      private def vreg_dead_after?(instr_slice : Indexable(UInt32), start_pc : Int32, max_pc : Int32, vreg : UInt8) : Bool
        limit = Math.min(start_pc + 48, max_pc)
        k = start_pc
        while k < limit
          ins = Instruction.new(instr_slice[k])
          case ins.opcode
          when Opcode::Return
            return ins.subop == ReturnSubOp::Nil.value || ins.subop == ReturnSubOp::Void.value || ins.dst != vreg
          when Opcode::Jump, Opcode::BranchZ, Opcode::BranchCmp, Opcode::LoopDecBr, Opcode::Sys, Opcode::FiberOp, Opcode::InlineAsm
            return false
          when Opcode::LoadImm, Opcode::LoadConst
            return true if ins.dst == vreg
          when Opcode::Move
            if ins.subop == MoveSubOp::Move32.value
              return false if ins.a == vreg
              return true if ins.dst == vreg
            else
              return false if ins.a == vreg || ins.b == vreg || ins.dst == vreg
            end
          when Opcode::Add, Opcode::Sub
            if (ins.opcode == Opcode::Add && ins.subop == AddSubOp::AddImm8.value) ||
               (ins.opcode == Opcode::Sub && (ins.subop == SubSubOp::NegI32.value || ins.subop == SubSubOp::SubImm8.value))
              return false if ins.a == vreg
            else
              return false if ins.a == vreg || ins.b == vreg
            end
            return true if ins.dst == vreg
          when Opcode::Mul, Opcode::DivMod, Opcode::Bitwise, Opcode::Shift, Opcode::Compare, Opcode::LoadMem, Opcode::SimdMmi, Opcode::Vec2Math, Opcode::ColorOp
            return false if ins.a == vreg || ins.b == vreg
            return true if ins.dst == vreg
          when Opcode::Test
            return false if ins.a == vreg || ((ins.subop == 6_u8 || ins.subop == 7_u8) && ins.b == vreg)
            return true if ins.dst == vreg
          when Opcode::Call
            return false if ins.subop == CallSubOp::Indirect.value || ins.subop == CallSubOp::TailcallIndirect.value
            tgt_fn = ins.imm16.to_i32
            argc = (tgt_fn >= 0 && tgt_fn < @fns.size) ? @fns[tgt_fn].argc.to_i32 : 16
            if vreg.to_i32 >= ins.dst.to_i32 + 1 && vreg.to_i32 <= ins.dst.to_i32 + argc
              return false
            end
            return true if ins.dst == vreg
          when Opcode::CallNative
            nid_u16 = raw_native_id(ins)
            return false if nid_u16 == NativeId::ExcPush.value
            if vreg.to_i32 >= ins.a.to_i32 && vreg.to_i32 <= ins.a.to_i32 + 8
              return false
            end
            return true if ins.dst == vreg
          else
            return false
          end
          k += 1
        end
        limit >= max_pc
      end

      private def try_emit_fused_peephole(
        pc : Int32,
        instr_slice : Indexable(UInt32),
        max_pc : Int32,
        targets : Set(Int32),
        emitter : MipsEmitter,
      ) : Int32
        return 0 if pc + 4 >= max_pc
        return 0 if targets.includes?(pc + 1) || targets.includes?(pc + 2) || targets.includes?(pc + 3) || targets.includes?(pc + 4)

        i0 = Instruction.new(instr_slice[pc])
        i1 = Instruction.new(instr_slice[pc + 1])
        i2 = Instruction.new(instr_slice[pc + 2])
        i3 = Instruction.new(instr_slice[pc + 3])
        i4 = Instruction.new(instr_slice[pc + 4])

        # 1. Static .bss global/class_property read & write (`emit_bss_slot_read` / `emit_bss_slot_write`)
        if i0.opcode == Opcode::LoadConst
          cidx = i0.imm16.to_i32
          if cidx >= 0 && cidx < @constants.size && @constants[cidx].type == ConstType::Int32
            addr = @constants[cidx].u32_val
            if addr >= MemoryMap::CLASS_PROP_BASE && addr < MemoryMap::BSS_LIMIT && (addr & 3_u32) == 0_u32
              if decode_signed_load_imm16(i1) == 0 && i1.dst != i0.dst &&
                 i2.opcode == Opcode::Move && i2.subop == 0_u8 && i2.a == i0.dst &&
                 i3.opcode == Opcode::Move && i3.subop == 0_u8 && i3.dst == (i2.dst &+ 1_u8) && i3.a == i1.dst
                seq = i2.dst
                if i4.opcode == Opcode::CallNative && i4.a == seq && raw_native_id(i4) == NativeId::PointerGet.value
                  out_r = i4.dst
                  if (i0.dst == out_r || vreg_dead_after?(instr_slice, pc + 5, max_pc, i0.dst)) &&
                     (i1.dst == out_r || vreg_dead_after?(instr_slice, pc + 5, max_pc, i1.dst)) &&
                     (seq == out_r || vreg_dead_after?(instr_slice, pc + 5, max_pc, seq)) &&
                     ((seq &+ 1_u8) == out_r || vreg_dead_after?(instr_slice, pc + 5, max_pc, seq &+ 1_u8))
                    hi = ((addr &+ 0x8000_u32) >> 16).to_i32 & 0xFFFF
                    raw_lo = (addr & 0xFFFF_u32).to_i32
                    lo = raw_lo >= 0x8000 ? raw_lo - 0x10000 : raw_lo
                    c_dst = prepare_vreg_write_reg(out_r)
                    emitter.lui(c_dst, hi)
                    emitter.lw(c_dst, lo, c_dst)
                    emitter.sw(c_dst, (out_r.to_i32 * 4), FP)
                    return 5
                  end
                elsif pc + 5 < max_pc && !targets.includes?(pc + 5) &&
                      i4.opcode == Opcode::Move && i4.subop == 0_u8 && i4.dst == (seq &+ 2_u8)
                  val_vreg = i4.a
                  i5 = Instruction.new(instr_slice[pc + 5])
                  if val_vreg != i0.dst && val_vreg != i1.dst && val_vreg != seq && val_vreg != (seq &+ 1_u8) &&
                     i5.opcode == Opcode::CallNative && i5.a == seq && raw_native_id(i5) == NativeId::PointerSet.value
                    out_r = i5.dst
                    if (i0.dst == out_r || vreg_dead_after?(instr_slice, pc + 6, max_pc, i0.dst)) &&
                       (i1.dst == out_r || vreg_dead_after?(instr_slice, pc + 6, max_pc, i1.dst)) &&
                       (seq == out_r || vreg_dead_after?(instr_slice, pc + 6, max_pc, seq)) &&
                       ((seq &+ 1_u8) == out_r || vreg_dead_after?(instr_slice, pc + 6, max_pc, seq &+ 1_u8)) &&
                       ((seq &+ 2_u8) == out_r || vreg_dead_after?(instr_slice, pc + 6, max_pc, seq &+ 2_u8))
                      known_val = @bb_known_ints[val_vreg]?
                      val_cannot_be_scratch = @release_mode || @zero_vregs.includes?(val_vreg) ||
                                              (known_val && (known_val.to_u32! < MemoryMap::SCRATCH_BASE || known_val.to_u32! >= MemoryMap::SCRATCH_LIMIT))
                      if val_cannot_be_scratch
                        r_val = load_vreg_src(val_vreg, emitter)
                        hi = ((addr &+ 0x8000_u32) >> 16).to_i32 & 0xFFFF
                        raw_lo = (addr & 0xFFFF_u32).to_i32
                        lo = raw_lo >= 0x8000 ? raw_lo - 0x10000 : raw_lo
                        emitter.lui(T0, hi)
                        emitter.sw(r_val, lo, T0)
                        unless vreg_dead_after?(instr_slice, pc + 6, max_pc, out_r)
                          if r_val == ZERO
                            store_vreg_zero(out_r, emitter)
                          else
                            emitter.sw(r_val, (out_r.to_i32 * 4), FP)
                            @zero_vregs.delete(out_r)
                            @bb_known_ints.delete(out_r)
                            3.times { |j| @cached_vregs[j] = -1 if @cached_vregs[j] == out_r.to_i32 }
                          end
                        end
                      else
                        @emitted_bss_store_chk = true
                        load_vreg_nocache(val_vreg, A0, emitter)
                        emitter.li(T0, addr)
                        invalidate_vreg_cache!
                        emitter.call("citrine_bss_store")
                        unless vreg_dead_after?(instr_slice, pc + 6, max_pc, out_r)
                          store_vreg(out_r, V0, emitter)
                        end
                      end
                      return 6
                    end
                  end
                end
              end
            end
          end
        end

        # 2. C-ABI struct field load/store staging window (`C_MEM_LOAD` & `C_MEM_STORE`)
        if sel = decode_signed_load_imm16(i0)
          seq = i0.dst
          if sel == CAbiDispatchOp::C_MEM_LOAD &&
             i1.opcode == Opcode::Move && i1.subop == 0_u8 && i1.dst == (seq &+ 1_u8) && i1.a != seq &&
             i2.dst == (seq &+ 2_u8) && i3.dst == (seq &+ 3_u8) &&
             i4.opcode == Opcode::CallNative && i4.a == seq && raw_native_id(i4) == NativeId::CAbiDispatch.value
            known_off = decode_signed_load_imm16(i2)
            mode = decode_signed_load_imm16(i3)
            if known_off && mode && known_off >= -32768 && known_off <= 32752 &&
               mode != CAbiDispatchOp::LOAD_F64_ALIGNED && mode != CAbiDispatchOp::LOAD_F64_PACKED
              out_r = i4.dst
              if (seq == out_r || vreg_dead_after?(instr_slice, pc + 5, max_pc, seq)) &&
                 ((seq &+ 1_u8) == out_r || vreg_dead_after?(instr_slice, pc + 5, max_pc, seq &+ 1_u8)) &&
                 ((seq &+ 2_u8) == out_r || vreg_dead_after?(instr_slice, pc + 5, max_pc, seq &+ 2_u8)) &&
                 ((seq &+ 3_u8) == out_r || vreg_dead_after?(instr_slice, pc + 5, max_pc, seq &+ 3_u8))
                r_base = load_vreg_src(i1.a, emitter)
                case mode
                when CAbiDispatchOp::LOAD_U8
                  c_dst = prepare_vreg_write_reg(out_r)
                  emitter.lbu(c_dst, known_off, r_base)
                  emitter.sw(c_dst, (out_r.to_i32 * 4), FP)
                when CAbiDispatchOp::LOAD_I8
                  c_dst = prepare_vreg_write_reg(out_r)
                  emitter.lb(c_dst, known_off, r_base)
                  emitter.sw(c_dst, (out_r.to_i32 * 4), FP)
                when CAbiDispatchOp::LOAD_U16_ALIGNED
                  c_dst = prepare_vreg_write_reg(out_r)
                  emitter.lhu(c_dst, known_off, r_base)
                  emitter.sw(c_dst, (out_r.to_i32 * 4), FP)
                when CAbiDispatchOp::LOAD_I16_ALIGNED
                  c_dst = prepare_vreg_write_reg(out_r)
                  emitter.lh(c_dst, known_off, r_base)
                  emitter.sw(c_dst, (out_r.to_i32 * 4), FP)
                when CAbiDispatchOp::LOAD_U16_PACKED
                  emitter.lbu(T2, known_off, r_base)
                  emitter.lbu(T3, known_off + 1, r_base)
                  emitter.sll(T3, T3, 8)
                  c_dst = prepare_vreg_write_reg(out_r)
                  emitter.or_(c_dst, T2, T3)
                  emitter.sw(c_dst, (out_r.to_i32 * 4), FP)
                when CAbiDispatchOp::LOAD_I16_PACKED
                  emitter.lbu(T2, known_off, r_base)
                  emitter.lb(T3, known_off + 1, r_base)
                  emitter.sll(T3, T3, 8)
                  c_dst = prepare_vreg_write_reg(out_r)
                  emitter.or_(c_dst, T2, T3)
                  emitter.sw(c_dst, (out_r.to_i32 * 4), FP)
                when CAbiDispatchOp::LOAD_U32_PACKED
                  emitter.lbu(V0, known_off, r_base)
                  emitter.lbu(T2, known_off + 1, r_base)
                  emitter.sll(T2, T2, 8)
                  emitter.or_(V0, V0, T2)
                  emitter.lbu(T2, known_off + 2, r_base)
                  emitter.sll(T2, T2, 16)
                  emitter.or_(V0, V0, T2)
                  emitter.lbu(T2, known_off + 3, r_base)
                  emitter.sll(T2, T2, 24)
                  c_dst = prepare_vreg_write_reg(out_r)
                  emitter.or_(c_dst, V0, T2)
                  emitter.sw(c_dst, (out_r.to_i32 * 4), FP)
                else
                  c_dst = prepare_vreg_write_reg(out_r)
                  emitter.lw(c_dst, known_off, r_base)
                  emitter.sw(c_dst, (out_r.to_i32 * 4), FP)
                end
                return 5
              end
            end
          elsif sel == CAbiDispatchOp::C_MEM_STORE && pc + 5 < max_pc && !targets.includes?(pc + 5) &&
                i1.opcode == Opcode::Move && i1.subop == 0_u8 && i1.dst == (seq &+ 1_u8) && i1.a != seq &&
                i2.dst == (seq &+ 2_u8) &&
                i3.opcode == Opcode::Move && i3.subop == 0_u8 && i3.dst == (seq &+ 3_u8) &&
                i3.a != seq && i3.a != (seq &+ 1_u8) && i3.a != (seq &+ 2_u8) &&
                i4.dst == (seq &+ 4_u8)
            i5 = Instruction.new(instr_slice[pc + 5])
            known_off = decode_signed_load_imm16(i2)
            mode = decode_signed_load_imm16(i4)
            if i5.opcode == Opcode::CallNative && i5.a == seq && raw_native_id(i5) == NativeId::CAbiDispatch.value &&
               known_off && mode && known_off >= -32768 && known_off <= 32752 &&
               mode != CAbiDispatchOp::STORE_F64_ALIGNED && mode != CAbiDispatchOp::STORE_F64_PACKED
              out_r = i5.dst
              if (seq == out_r || vreg_dead_after?(instr_slice, pc + 6, max_pc, seq)) &&
                 ((seq &+ 1_u8) == out_r || vreg_dead_after?(instr_slice, pc + 6, max_pc, seq &+ 1_u8)) &&
                 ((seq &+ 2_u8) == out_r || vreg_dead_after?(instr_slice, pc + 6, max_pc, seq &+ 2_u8)) &&
                 ((seq &+ 3_u8) == out_r || vreg_dead_after?(instr_slice, pc + 6, max_pc, seq &+ 3_u8)) &&
                 ((seq &+ 4_u8) == out_r || vreg_dead_after?(instr_slice, pc + 6, max_pc, seq &+ 4_u8))
                r_base = load_vreg_src(i1.a, emitter)
                r_val = load_vreg_src(i3.a, emitter, pin: r_base)
                case mode
                when CAbiDispatchOp::STORE_U8
                  emitter.sb(r_val, known_off, r_base)
                when CAbiDispatchOp::STORE_U16_ALIGNED
                  emitter.sh(r_val, known_off, r_base)
                when CAbiDispatchOp::STORE_U16_PACKED
                  emitter.sb(r_val, known_off, r_base)
                  emitter.srl(T3, r_val, 8)
                  emitter.sb(T3, known_off + 1, r_base)
                when CAbiDispatchOp::STORE_U32_PACKED
                  emitter.sb(r_val, known_off, r_base)
                  emitter.srl(T3, r_val, 8)
                  emitter.sb(T3, known_off + 1, r_base)
                  emitter.srl(T3, r_val, 16)
                  emitter.sb(T3, known_off + 2, r_base)
                  emitter.srl(T3, r_val, 24)
                  emitter.sb(T3, known_off + 3, r_base)
                else
                  emitter.sw(r_val, known_off, r_base)
                end
                unless vreg_dead_after?(instr_slice, pc + 6, max_pc, out_r)
                  if r_val == ZERO
                    store_vreg_zero(out_r, emitter)
                  else
                    emitter.sw(r_val, (out_r.to_i32 * 4), FP)
                    @zero_vregs.delete(out_r)
                    @bb_known_ints.delete(out_r)
                    3.times { |j| @cached_vregs[j] = -1 if @cached_vregs[j] == out_r.to_i32 }
                  end
                end
                return 6
              end
            end
          end
        end

        0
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
            if dst != a
              prev_known = @bb_known_ints[a]?
              if @zero_vregs.includes?(a)
                store_vreg_zero(dst, emitter)
              else
                ai = a.to_i32
                di = dst.to_i32
                cached_a_slot = -1
                3.times do |i|
                  if @cached_vregs[i] == ai
                    cached_a_slot = i
                    break
                  end
                end
                if cached_a_slot >= 0
                  c_phys = CACHE_PHYS_REGS[cached_a_slot]
                  emitter.sw(c_phys, (di * 4), FP)
                  @zero_vregs.delete(dst)
                  @bb_known_ints.delete(dst)
                  3.times do |j|
                    @cached_vregs[j] = -1 if @cached_vregs[j] == di
                  end
                else
                  c_phys = prepare_vreg_write_reg(dst)
                  emitter.lw(c_phys, (ai * 4), FP)
                  emitter.sw(c_phys, (di * 4), FP)
                end
                @bb_known_ints[dst] = prev_known if prev_known
              end
            end
          end
        when Opcode::LoadImm
          case subop
          when 0 # Nil
            store_vreg_zero(dst, emitter)
          when 1 # Bool
            if instr.imm16 == 0_u16
              store_vreg_zero(dst, emitter)
            else
              c_phys = prepare_vreg_write_reg(dst)
              emitter.ori(c_phys, ZERO, instr.imm16.to_i32)
              emitter.sw(c_phys, (dst.to_i32 * 4), FP)
              @bb_known_ints[dst] = instr.imm16.to_i32
            end
          when 2 # Int16
            raw_imm = instr.imm16.to_i32
            signed_imm = raw_imm >= 0x8000 ? raw_imm - 0x10000 : raw_imm
            if signed_imm == 0
              store_vreg_zero(dst, emitter)
            else
              c_phys = prepare_vreg_write_reg(dst)
              emitter.li(c_phys, signed_imm)
              emitter.sw(c_phys, (dst.to_i32 * 4), FP)
              @bb_known_ints[dst] = signed_imm
            end
          when 3, 5 # UInt16, Zero
            if instr.imm16 == 0_u16
              store_vreg_zero(dst, emitter)
            else
              c_phys = prepare_vreg_write_reg(dst)
              emitter.li(c_phys, instr.imm16.to_i32)
              emitter.sw(c_phys, (dst.to_i32 * 4), FP)
              @bb_known_ints[dst] = instr.imm16.to_i32
            end
          when 4 # Upper16
            if instr.imm16 == 0_u16
              store_vreg_zero(dst, emitter)
            else
              c_phys = prepare_vreg_write_reg(dst)
              emitter.lui(c_phys, instr.imm16.to_i32)
              emitter.sw(c_phys, (dst.to_i32 * 4), FP)
              @bb_known_ints[dst] = (instr.imm16.to_i32 << 16)
            end
          when 6 # MinusOne
            c_phys = prepare_vreg_write_reg(dst)
            emitter.li(c_phys, -1)
            emitter.sw(c_phys, (dst.to_i32 * 4), FP)
            @bb_known_ints[dst] = -1
          else
            c_phys = prepare_vreg_write_reg(dst)
            emitter.li(c_phys, instr.imm16.to_i32)
            emitter.sw(c_phys, (dst.to_i32 * 4), FP)
            @bb_known_ints[dst] = instr.imm16.to_i32
          end
        when Opcode::LoadConst
          const_idx = instr.imm16.to_i32
          if const_idx >= 0 && const_idx < @constants.size
            cm = @constants[const_idx]
            if cm.type == ConstType::String
              c_phys = prepare_vreg_write_reg(dst)
              if str_addr = rodata.const_str_addrs[const_idx]?
                emitter.li(c_phys, str_addr)
              else
                emitter.la(c_phys, "str_const_#{const_idx}")
              end
              emitter.sw(c_phys, (dst.to_i32 * 4), FP)
            elsif cm.u32_val == 0_u32
              store_vreg_zero(dst, emitter)
            else
              c_phys = prepare_vreg_write_reg(dst)
              emitter.li(c_phys, cm.u32_val)
              emitter.sw(c_phys, (dst.to_i32 * 4), FP)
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
            load_vreg_nocache(a, A0, emitter)
            load_vreg_nocache(b, A1, emitter)
            invalidate_vreg_cache!
            emitter.call("Citrine_StringConcat")
            store_vreg(dst, V0, emitter)
          when AddSubOp::AddImm8.value
            ra = load_vreg_src(a, emitter)
            c_dst = prepare_vreg_write_reg(dst)
            emitter.addiu(c_dst, ra, instr.offset8.to_i32)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          else
            ra = load_vreg_src(a, emitter)
            rb = load_vreg_src(b, emitter, pin: ra)
            c_dst = prepare_vreg_write_reg(dst)
            emitter.addu(c_dst, ra, rb)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          end
        when Opcode::Sub
          case subop
          when SubSubOp::NegI32.value
            ra = load_vreg_src(a, emitter)
            c_dst = prepare_vreg_write_reg(dst)
            emitter.subu(c_dst, ZERO, ra)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          when SubSubOp::SubImm8.value
            ra = load_vreg_src(a, emitter)
            c_dst = prepare_vreg_write_reg(dst)
            emitter.addiu(c_dst, ra, -instr.offset8.to_i32)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          else
            ra = load_vreg_src(a, emitter)
            rb = load_vreg_src(b, emitter, pin: ra)
            c_dst = prepare_vreg_write_reg(dst)
            emitter.subu(c_dst, ra, rb)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          end
        when Opcode::Mul
          case subop
          when MulSubOp::MulHi.value
            ra = load_vreg_src(a, emitter)
            rb = load_vreg_src(b, emitter, pin: ra)
            emitter.mult(ra, rb)
            c_dst = prepare_vreg_write_reg(dst)
            emitter.mfhi(c_dst)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          when MulSubOp::MuluHi.value
            ra = load_vreg_src(a, emitter)
            rb = load_vreg_src(b, emitter, pin: ra)
            emitter.multu(ra, rb)
            c_dst = prepare_vreg_write_reg(dst)
            emitter.mfhi(c_dst)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          when MulSubOp::MulImm8.value
            ra = load_vreg_src(a, emitter)
            emitter.li(T1, instr.offset8.to_i32)
            emitter.mult(ra, T1)
            c_dst = prepare_vreg_write_reg(dst)
            emitter.mflo(c_dst)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          else
            ra = load_vreg_src(a, emitter)
            rb = load_vreg_src(b, emitter, pin: ra)
            emitter.mult(ra, rb)
            c_dst = prepare_vreg_write_reg(dst)
            emitter.mflo(c_dst)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          end
        when Opcode::DivMod
          @emitted_div_zero = true
          load_vreg_nocache(a, A0, emitter)
          load_vreg_nocache(b, A1, emitter)
          invalidate_vreg_cache!
          case subop
          when DivModSubOp::DivU32.value
            @emitted_div_u32 = true
            emitter.call("citrine_div_u32")
          when DivModSubOp::ModU32.value
            @emitted_mod_u32 = true
            emitter.call("citrine_mod_u32")
          when DivModSubOp::TdivS32.value
            @emitted_tdiv_s32 = true
            emitter.call("citrine_tdiv_s32")
          when DivModSubOp::TremS32.value
            @emitted_trem_s32 = true
            emitter.call("citrine_trem_s32")
          when DivModSubOp::ModS32.value
            @emitted_mod_s32 = true
            emitter.call("citrine_mod_s32")
          else
            @emitted_div_s32 = true
            emitter.call("citrine_div_s32")
          end
          store_vreg(dst, V0, emitter)
        when Opcode::Bitwise
          ra = load_vreg_src(a, emitter)
          rb = load_vreg_src(b, emitter, pin: ra)
          c_dst = prepare_vreg_write_reg(dst)
          case subop
          when 0 then emitter.and_(c_dst, ra, rb)
          when 1 then emitter.or_(c_dst, ra, rb)
          when 2 then emitter.xor_(c_dst, ra, rb)
          when 3 then emitter.nor(c_dst, ra, rb)
          when 4
            emitter.nor(T2, rb, ZERO)
            emitter.and_(c_dst, ra, T2)
          when 5
            emitter.xor_(c_dst, ra, rb)
            emitter.nor(c_dst, c_dst, ZERO)
          else
            emitter.and_(c_dst, ra, rb)
          end
          emitter.sw(c_dst, (dst.to_i32 * 4), FP)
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
          case subop
          when 0 # Eq
            @emitted_fast_val_eq = true
            load_vreg_nocache(a, A0, emitter)
            load_vreg_nocache(b, A1, emitter)
            invalidate_vreg_cache!
            emitter.call("citrine_fast_val_eq")
            store_vreg(dst, V0, emitter)
          when 1 # Ne
            @emitted_fast_val_eq = true
            load_vreg_nocache(a, A0, emitter)
            load_vreg_nocache(b, A1, emitter)
            invalidate_vreg_cache!
            emitter.call("citrine_fast_val_eq")
            c_dst = prepare_vreg_write_reg(dst)
            emitter.xori(c_dst, V0, 1)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          when 2
            ra = load_vreg_src(a, emitter)
            rb = load_vreg_src(b, emitter, pin: ra)
            c_dst = prepare_vreg_write_reg(dst)
            emitter.slt(c_dst, ra, rb)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          when 3
            ra = load_vreg_src(a, emitter)
            rb = load_vreg_src(b, emitter, pin: ra)
            c_dst = prepare_vreg_write_reg(dst)
            emitter.slt(c_dst, rb, ra)
            emitter.xori(c_dst, c_dst, 1)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          when 4
            ra = load_vreg_src(a, emitter)
            rb = load_vreg_src(b, emitter, pin: ra)
            c_dst = prepare_vreg_write_reg(dst)
            emitter.slt(c_dst, rb, ra)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          when 5
            ra = load_vreg_src(a, emitter)
            rb = load_vreg_src(b, emitter, pin: ra)
            c_dst = prepare_vreg_write_reg(dst)
            emitter.slt(c_dst, ra, rb)
            emitter.xori(c_dst, c_dst, 1)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          when 6
            load_vreg_nocache(a, A0, emitter)
            load_vreg_nocache(b, A1, emitter)
            invalidate_vreg_cache!
            emitter.call("Citrine_StrCmp")
            store_vreg(dst, V0, emitter)
          when 7
            ra = load_vreg_src(a, emitter)
            rb = load_vreg_src(b, emitter, pin: ra)
            c_dst = prepare_vreg_write_reg(dst)
            emitter.xor_(c_dst, ra, rb)
            emitter.sltiu(c_dst, c_dst, 1)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          else
            ra = load_vreg_src(a, emitter)
            rb = load_vreg_src(b, emitter, pin: ra)
            c_dst = prepare_vreg_write_reg(dst)
            emitter.slt(c_dst, ra, rb)
            emitter.sw(c_dst, (dst.to_i32 * 4), FP)
          end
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
          r_cond = peek_vreg_or_load(dst, T0, emitter)
          invalidate_vreg_cache!
          case subop
          when BranchZSubOp::Truthy.value, BranchZSubOp::Nonzero.value
            emitter.bnez(r_cond, tgt_lbl)
          when BranchZSubOp::Falsy.value, BranchZSubOp::Zero.value
            emitter.beqz(r_cond, tgt_lbl)
          when BranchZSubOp::Pos.value
            emitter.bgtz(r_cond, tgt_lbl)
          when BranchZSubOp::Neg.value
            emitter.bltz(r_cond, tgt_lbl)
          else
            emitter.bnez(r_cond, tgt_lbl)
          end
          emitter.nop
        when Opcode::BranchCmp
          target_pc = pc + 1 + instr.offset8.to_i32
          tgt_lbl = "fn_#{fn_idx}_pc_#{target_pc}"
          case subop
          when 0 # Beq
            @emitted_fast_val_eq = true
            load_vreg_nocache(dst, A0, emitter)
            load_vreg_nocache(a, A1, emitter)
            invalidate_vreg_cache!
            emitter.call("citrine_fast_val_eq")
            emitter.bnez(V0, tgt_lbl)
            emitter.nop
          when 1 # Bne
            @emitted_fast_val_eq = true
            load_vreg_nocache(dst, A0, emitter)
            load_vreg_nocache(a, A1, emitter)
            invalidate_vreg_cache!
            emitter.call("citrine_fast_val_eq")
            emitter.beqz(V0, tgt_lbl)
            emitter.nop
          when 2
            r0 = peek_vreg_or_load(dst, T0, emitter)
            r1 = peek_vreg_or_load(a, T1, emitter)
            invalidate_vreg_cache!
            emitter.slt(T2, r0, r1)
            emitter.bnez(T2, tgt_lbl)
            emitter.nop
          when 3
            r0 = peek_vreg_or_load(dst, T0, emitter)
            r1 = peek_vreg_or_load(a, T1, emitter)
            invalidate_vreg_cache!
            emitter.slt(T2, r1, r0)
            emitter.beqz(T2, tgt_lbl)
            emitter.nop
          when 4
            r0 = peek_vreg_or_load(dst, T0, emitter)
            r1 = peek_vreg_or_load(a, T1, emitter)
            invalidate_vreg_cache!
            emitter.slt(T2, r1, r0)
            emitter.bnez(T2, tgt_lbl)
            emitter.nop
          when 5
            r0 = peek_vreg_or_load(dst, T0, emitter)
            r1 = peek_vreg_or_load(a, T1, emitter)
            invalidate_vreg_cache!
            emitter.slt(T2, r0, r1)
            emitter.beqz(T2, tgt_lbl)
            emitter.nop
          else
            r0 = peek_vreg_or_load(dst, T0, emitter)
            r1 = peek_vreg_or_load(a, T1, emitter)
            invalidate_vreg_cache!
            emitter.beq(r0, r1, tgt_lbl)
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
            caller_bytes = ((Math.max(fn.num_regs.to_i32, 1) * 4) + 15) & ~15

            @needed_fcall_stubs << target_fn
            emitter.li(A0, caller_bytes)
            emitter.addiu(A1, FP, (dst.to_i32 + 1) * 4) if target_argc > 0
            emitter.call("fcall_#{target_fn}")
            store_vreg(dst, V0, emitter)
          end
        when Opcode::Return
          if subop == ReturnSubOp::Nil.value || subop == ReturnSubOp::Void.value
            emitter.move(V0, ZERO)
          else
            load_vreg_nocache(dst, V0, emitter)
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
