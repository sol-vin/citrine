require "../mips_compiler"
require "../../compiler/c_abi_compiler"
require "../c_abi_linker"

module Citrine
  module ISO
    class MipsCompiler
      private record O32ArgPlan,
        kind : CAbiPrimKind,
        word_slot : Int32,
        in_fpu : Bool,
        is_pair64 : Bool

      private def compute_o32_arg_plans(param_kinds : Array(CAbiPrimKind), variadic : Bool) : Tuple(Array(O32ArgPlan), Int32)
        plans = Array(O32ArgPlan).new(param_kinds.size)
        cursor = 0
        leading_floats = !variadic

        param_kinds.each do |pk|
          case pk
          when CAbiPrimKind::Float64, CAbiPrimKind::Int64, CAbiPrimKind::UInt64
            leading_floats = false
            cursor = (cursor + 1) & ~1
            plans << O32ArgPlan.new(pk, cursor, false, true)
            cursor += 2
          when CAbiPrimKind::Float32
            use_fpu = leading_floats && (cursor == 0 || cursor == 1)
            leading_floats = false unless use_fpu
            plans << O32ArgPlan.new(pk, cursor, use_fpu, false)
            cursor += 1
          else
            leading_floats = false
            plans << O32ArgPlan.new(pk, cursor, false, false)
            cursor += 1
          end
        end

        {plans, cursor}
      end

      private def emit_narrow_c_normalize(reg : Int32, kind : CAbiPrimKind, emitter : MipsEmitter)
        case kind
        when CAbiPrimKind::Bool
          emitter.sltu(reg, ZERO, reg)
        when CAbiPrimKind::UInt8
          emitter.andi(reg, reg, 0xFF)
        when CAbiPrimKind::Int8
          emitter.sll(reg, reg, 24)
          emitter.sra(reg, reg, 24)
        when CAbiPrimKind::UInt16
          emitter.andi(reg, reg, 0xFFFF)
        when CAbiPrimKind::Int16
          emitter.sll(reg, reg, 16)
          emitter.sra(reg, reg, 16)
        end
      end

      # Emits `NativeId::CAbiDispatch` (`69`):
      #   - `selector >= 0`: direct inline MIPS O32 call to imported C/C++ symbol
      #   - `selector < 0`: `CAbiDispatchOp` (`PROC_TO_C_PTR`, `FIXED_MUL16`, `FIXED_DIV16`,
      #     `ENCODE_ADPCM_BLOCKS`, `C_MEM_LOAD`, `C_MEM_STORE`, `EXTERN_VAR_ADDR`)
      private def emit_c_abi_dispatch_native(
        dst : Int32,
        base : Int32,
        fn_idx : Int32,
        pc : Int32,
        emitter : MipsEmitter,
      )
        sel = @bb_known_ints[base.to_u8]?
        if sel.nil?
          store_vreg_zero(dst.to_u8, emitter)
          return
        end

        if sel >= 0
          emit_c_import_o32_call(sel, dst, base + 1, emitter)
          return
        end

        case sel
        when CAbiDispatchOp::FIXED_MUL16
          load_vreg((base + 1).to_u8, T0, emitter)
          load_vreg((base + 2).to_u8, T1, emitter)
          emitter.mult(T0, T1)
          emitter.mflo(T2)
          emitter.mfhi(T3)
          emitter.srl(T2, T2, 16)
          emitter.sll(T3, T3, 16)
          emitter.or_(V0, T2, T3)
          store_vreg(dst.to_u8, V0, emitter)
        when CAbiDispatchOp::FIXED_DIV16
          load_vreg((base + 1).to_u8, A0, emitter)
          load_vreg((base + 2).to_u8, A1, emitter)
          invalidate_vreg_cache!
          emitter.call("Citrine_FixedDiv16")
          store_vreg(dst.to_u8, V0, emitter)
        when CAbiDispatchOp::ENCODE_ADPCM_BLOCKS
          emit_c_abi_call(NativeAbiSpec.new("Citrine_EncodeAdpcmBlocks", 6), dst, base + 1, emitter)
        when CAbiDispatchOp::PROC_TO_C_PTR
          sig_idx = @bb_known_ints[(base + 2).to_u8]? || 0
          load_vreg((base + 1).to_u8, A0, emitter)
          invalidate_vreg_cache!
          emitter.call("ccballoc_#{sig_idx}")
          store_vreg(dst.to_u8, V0, emitter)
        when CAbiDispatchOp::EXTERN_VAR_ADDR
          ext_idx = @bb_known_ints[(base + 1).to_u8]? || 0
          prof = @profile
          plan = @c_link_plan
          if prof && (ev = prof.c_extern_vars[ext_idx]?)
            if plan && (vaddr = plan.known_data_vaddr(ev.c_symbol))
              emitter.li(V0, vaddr)
            else
              lbl = plan ? plan.call_label_for(ev.c_symbol) : "clnk_#{ev.c_symbol}"
              emitter.la(V0, lbl)
            end
            store_vreg(dst.to_u8, V0, emitter)
          else
            store_vreg_zero(dst.to_u8, emitter)
          end
        when CAbiDispatchOp::C_MEM_LOAD
          emit_c_mem_load_op(dst, base + 1, emitter)
        when CAbiDispatchOp::C_MEM_STORE
          emit_c_mem_store_op(dst, base + 1, emitter)
        when CAbiDispatchOp::C_MEM_COPY
          load_vreg((base + 1).to_u8, A0, emitter)
          load_vreg((base + 2).to_u8, A1, emitter)
          if known_len = @bb_known_ints[(base + 3).to_u8]?
            emitter.li(A2, known_len)
          else
            load_vreg((base + 3).to_u8, A2, emitter)
          end
          invalidate_vreg_cache!
          emitter.call("cshim_memcpy")
          store_vreg(dst.to_u8, V0, emitter)
        else
          store_vreg_zero(dst.to_u8, emitter)
        end
      end

      private def emit_c_mem_load_op(dst : Int32, arg_base : Int32, emitter : MipsEmitter)
        known_off = @bb_known_ints[(arg_base + 1).to_u8]?
        mode = @bb_known_ints[(arg_base + 2).to_u8]? || CAbiDispatchOp::LOAD_U32_ALIGNED

        load_vreg(arg_base.to_u8, T0, emitter)
        imm_off = 0
        if known_off && known_off >= -32768 && known_off <= 32760
          imm_off = known_off
        else
          load_vreg((arg_base + 1).to_u8, T1, emitter)
          emitter.addu(T0, T0, T1)
        end

        case mode
        when CAbiDispatchOp::LOAD_U8
          emitter.lbu(V0, imm_off, T0)
        when CAbiDispatchOp::LOAD_I8
          emitter.lb(V0, imm_off, T0)
        when CAbiDispatchOp::LOAD_U16_ALIGNED
          emitter.lhu(V0, imm_off, T0)
        when CAbiDispatchOp::LOAD_I16_ALIGNED
          emitter.lh(V0, imm_off, T0)
        when CAbiDispatchOp::LOAD_U16_PACKED
          emitter.lbu(T2, imm_off, T0)
          emitter.lbu(T3, imm_off + 1, T0)
          emitter.sll(T3, T3, 8)
          emitter.or_(V0, T2, T3)
        when CAbiDispatchOp::LOAD_I16_PACKED
          emitter.lbu(T2, imm_off, T0)
          emitter.lb(T3, imm_off + 1, T0) # hardware sign-extends MSB!
          emitter.sll(T3, T3, 8)
          emitter.or_(V0, T2, T3)
        when CAbiDispatchOp::LOAD_U32_PACKED
          emitter.lbu(V0, imm_off, T0)
          emitter.lbu(T2, imm_off + 1, T0)
          emitter.sll(T2, T2, 8)
          emitter.or_(V0, V0, T2)
          emitter.lbu(T2, imm_off + 2, T0)
          emitter.sll(T2, T2, 16)
          emitter.or_(V0, V0, T2)
          emitter.lbu(T2, imm_off + 3, T0)
          emitter.sll(T2, T2, 24)
          emitter.or_(V0, V0, T2)
        when CAbiDispatchOp::LOAD_F64_ALIGNED
          emitter.lw(A0, imm_off, T0)
          emitter.lw(A1, imm_off + 4, T0)
          invalidate_vreg_cache!
          emitter.call("cshim___truncdfsf2")
          emitter.mfc1(V0, F0)
        when CAbiDispatchOp::LOAD_F64_PACKED
          emitter.lbu(A0, imm_off, T0)
          emitter.lbu(T2, imm_off + 1, T0)
          emitter.sll(T2, T2, 8)
          emitter.or_(A0, A0, T2)
          emitter.lbu(T2, imm_off + 2, T0)
          emitter.sll(T2, T2, 16)
          emitter.or_(A0, A0, T2)
          emitter.lbu(T2, imm_off + 3, T0)
          emitter.sll(T2, T2, 24)
          emitter.or_(A0, A0, T2)
          emitter.lbu(A1, imm_off + 4, T0)
          emitter.lbu(T2, imm_off + 5, T0)
          emitter.sll(T2, T2, 8)
          emitter.or_(A1, A1, T2)
          emitter.lbu(T2, imm_off + 6, T0)
          emitter.sll(T2, T2, 16)
          emitter.or_(A1, A1, T2)
          emitter.lbu(T2, imm_off + 7, T0)
          emitter.sll(T2, T2, 24)
          emitter.or_(A1, A1, T2)
          invalidate_vreg_cache!
          emitter.call("cshim___truncdfsf2")
          emitter.mfc1(V0, F0)
        else # LOAD_U32_ALIGNED
          emitter.lw(V0, imm_off, T0)
        end

        store_vreg(dst.to_u8, V0, emitter)
      end

      private def emit_c_mem_store_op(dst : Int32, arg_base : Int32, emitter : MipsEmitter)
        known_off = @bb_known_ints[(arg_base + 1).to_u8]?
        mode = @bb_known_ints[(arg_base + 3).to_u8]? || CAbiDispatchOp::STORE_U32_ALIGNED

        load_vreg(arg_base.to_u8, T0, emitter)
        imm_off = 0
        if known_off && known_off >= -32768 && known_off <= 32756
          imm_off = known_off
        else
          load_vreg((arg_base + 1).to_u8, T1, emitter)
          emitter.addu(T0, T0, T1)
        end
        load_vreg((arg_base + 2).to_u8, T2, emitter)

        case mode
        when CAbiDispatchOp::STORE_U8
          emitter.sb(T2, imm_off, T0)
        when CAbiDispatchOp::STORE_U16_ALIGNED
          emitter.sh(T2, imm_off, T0)
        when CAbiDispatchOp::STORE_U16_PACKED
          emitter.sb(T2, imm_off, T0)
          emitter.srl(T3, T2, 8)
          emitter.sb(T3, imm_off + 1, T0)
        when CAbiDispatchOp::STORE_U32_PACKED
          emitter.sb(T2, imm_off, T0)
          emitter.srl(T3, T2, 8)
          emitter.sb(T3, imm_off + 1, T0)
          emitter.srl(T3, T2, 16)
          emitter.sb(T3, imm_off + 2, T0)
          emitter.srl(T3, T2, 24)
          emitter.sb(T3, imm_off + 3, T0)
        when CAbiDispatchOp::STORE_F64_ALIGNED
          emitter.addiu(SP, SP, -16)
          emitter.addiu(T3, T0, imm_off)
          emitter.sw(T3, 0, SP)
          emitter.sw(T2, 4, SP)
          emitter.mtc1(T2, F12)
          invalidate_vreg_cache!
          emitter.call("cshim___extendsfdf2")
          emitter.lw(T3, 0, SP)
          emitter.lw(T2, 4, SP)
          emitter.addiu(SP, SP, 16)
          emitter.sw(V0, 0, T3)
          emitter.sw(V1, 4, T3)
        when CAbiDispatchOp::STORE_F64_PACKED
          emitter.addiu(SP, SP, -16)
          emitter.addiu(T3, T0, imm_off)
          emitter.sw(T3, 0, SP)
          emitter.sw(T2, 4, SP)
          emitter.mtc1(T2, F12)
          invalidate_vreg_cache!
          emitter.call("cshim___extendsfdf2")
          emitter.lw(T3, 0, SP)
          emitter.lw(T2, 4, SP)
          emitter.addiu(SP, SP, 16)
          emitter.sb(V0, 0, T3)
          emitter.srl(T1, V0, 8)
          emitter.sb(T1, 1, T3)
          emitter.srl(T1, V0, 16)
          emitter.sb(T1, 2, T3)
          emitter.srl(T1, V0, 24)
          emitter.sb(T1, 3, T3)
          emitter.sb(V1, 4, T3)
          emitter.srl(T1, V1, 8)
          emitter.sb(T1, 5, T3)
          emitter.srl(T1, V1, 16)
          emitter.sb(T1, 6, T3)
          emitter.srl(T1, V1, 24)
          emitter.sb(T1, 7, T3)
        else # STORE_U32_ALIGNED
          emitter.sw(T2, imm_off, T0)
        end

        store_vreg(dst.to_u8, T2, emitter)
      end

      # Emits a full MIPS O32 call into compiled C/C++ or freestanding runtime shim code.
      private def emit_c_import_o32_call(import_idx : Int32, dst : Int32, arg_vreg_base : Int32, emitter : MipsEmitter)
        prof = @profile
        unless prof && (imp = prof.c_imports[import_idx]?)
          store_vreg_zero(dst.to_u8, emitter)
          return
        end

        target_lbl = if plan = @c_link_plan
                       plan.call_label_for(imp.c_symbol)
                     elsif RuntimeSubroutines.provides_c_shim?(imp.c_symbol)
                       RuntimeSubroutines.c_shim_label(imp.c_symbol)
                     else
                       "clnk_#{imp.c_symbol}"
                     end

        plans, total_words = compute_o32_arg_plans(imp.param_kinds, imp.variadic)
        arg_area_bytes = ((Math.max(total_words, 4) * 4) + 15) & ~15
        save_base = arg_area_bytes
        frame_bytes = arg_area_bytes + 16 # 16B-aligned frame: [0..arg_area_bytes-1] O32 args, [save_base..+12] FP/GP/prev_c_fp

        invalidate_vreg_cache!
        emitter.addiu(SP, SP, -frame_bytes)
        emitter.sw(FP, save_base + 0, SP)
        emitter.sw(GP, save_base + 4, SP)
        emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
        emitter.lw(T1, MemoryMap::SPRAM_C_SAVED_FP, T0)
        emitter.sw(T1, save_base + 8, SP)
        emitter.sw(FP, MemoryMap::SPRAM_C_SAVED_FP, T0)

        # Stage all O32 argument word slots into [0..total_words*4)($sp) while $fp still points to Citrine's frame
        plans.each_with_index do |ap, idx|
          v_off = (arg_vreg_base + idx) * 4
          if ap.kind == CAbiPrimKind::Float64
            emitter.lwc1(F12, v_off, FP)
            emitter.call("cshim___extendsfdf2")
            emitter.sw(V0, ap.word_slot * 4, SP)
            emitter.sw(V1, (ap.word_slot + 1) * 4, SP)
          elsif ap.kind == CAbiPrimKind::Int64
            emitter.lw(T0, v_off, FP)
            emitter.sra(T1, T0, 31)
            emitter.sw(T0, ap.word_slot * 4, SP)
            emitter.sw(T1, (ap.word_slot + 1) * 4, SP)
          elsif ap.kind == CAbiPrimKind::UInt64
            emitter.lw(T0, v_off, FP)
            emitter.sw(T0, ap.word_slot * 4, SP)
            emitter.sw(ZERO, (ap.word_slot + 1) * 4, SP)
          else
            emitter.lw(T0, v_off, FP)
            emit_narrow_c_normalize(T0, ap.kind, emitter)
            emitter.sw(T0, ap.word_slot * 4, SP)
          end
        end

        # Populate MIPS O32 argument registers ($a0..$a3 and leading $f12/$f14) from staged slots
        Math.min(total_words, 4).times do |slot|
          emitter.lw(ARG_REGS[slot], slot * 4, SP)
        end
        plans.each do |ap|
          if ap.in_fpu
            if ap.word_slot == 0
              emitter.lwc1(F12, 0, SP)
            elsif ap.word_slot == 1
              emitter.lwc1(F14, 4, SP)
            end
          end
        end

        emitter.jal(target_lbl)
        emitter.nop

        # Convert return value before restoring $sp
        case imp.ret_kind
        when CAbiPrimKind::Void
          emitter.move(V0, ZERO)
        when CAbiPrimKind::Float32
          emitter.mfc1(V0, F0)
        when CAbiPrimKind::Float64
          emitter.move(A0, V0)
          emitter.move(A1, V1)
          emitter.call("cshim___truncdfsf2")
          emitter.mfc1(V0, F0)
        else
          emit_narrow_c_normalize(V0, imp.ret_kind, emitter)
        end

        # Restore Citrine's $fp, $gp, and nested SPRAM_C_SAVED_FP
        emitter.lw(FP, save_base + 0, SP)
        emitter.lw(GP, save_base + 4, SP)
        emitter.lw(T1, save_base + 8, SP)
        emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
        emitter.sw(T1, MemoryMap::SPRAM_C_SAVED_FP, T0)
        emitter.addiu(SP, SP, frame_bytes)

        store_vreg(dst.to_u8, V0, emitter)
      end

      # Emits all reverse C->Crystal exported `fun` trampolines, `Proc#pointer` 16-slot callback pools,
      # and `cabi_dispatch_c_proc` (for invoking `Proc(T..., R).new(c_fn_ptr)` from Crystal).
      private def emit_c_abi_bridges(emitter : MipsEmitter)
        prof = @profile
        return unless prof

        prof.c_exports.each do |exp|
          emit_c_export_trampoline(exp, emitter)
        end

        prof.c_callback_sigs.keys.sort!.each do |sig_idx|
          emit_c_callback_pool(prof.c_callback_sigs[sig_idx], emitter)
        end

        unless prof.c_callback_sigs.empty?
          emit_c_proc_dispatcher(prof, emitter)
        end
      end

      # Emits helper calculating active Citrine `$fp` (in `S0`), saved `SPRAM_ACTIVE_REG_END` (`S1`),
      # saved `SPRAM_OVERFLOW_PTR` (`S2`), and safe `caller_bytes` (`S3`) when C calls back into Crystal.
      private def emit_load_citrine_fp_and_caller_bytes(tag : String, emitter : MipsEmitter)
        emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
        emitter.lw(S0, MemoryMap::SPRAM_C_SAVED_FP, T0)
        emitter.bnez(S0, "#{tag}_fp_ok")
        emitter.nop
        emitter.ori(S0, T0, MemoryMap::SPRAM_REG_WINDOW_BASE)
        emitter.label("#{tag}_fp_ok")

        emitter.lw(S1, MemoryMap::SPRAM_ACTIVE_REG_END, T0)
        emitter.lw(S2, MemoryMap::SPRAM_OVERFLOW_PTR, T0)
        emitter.li(S3, 256)
        emitter.sltu(T1, S0, T0)
        emitter.bnez(T1, "#{tag}_rdram")
        emitter.nop
        emitter.subu(T2, S1, S0)
        emitter.addiu(T2, T2, 15)
        emitter.addiu(T3, ZERO, -16)
        emitter.and_(T2, T2, T3)
        emitter.sltu(T1, S3, T2)
        emitter.beqz(T1, "#{tag}_ready")
        emitter.nop
        emitter.move(S3, T2)
        emitter.j("#{tag}_ready")
        emitter.nop

        emitter.label("#{tag}_rdram")
        emitter.lui(T1, (MemoryMap::FIBER_SLOTS_BASE >> 16).to_i32)
        emitter.sltu(T1, S0, T1)
        emitter.beqz(T1, "#{tag}_fiber")
        emitter.nop
        emitter.subu(T2, S2, S0)
        emitter.addiu(T2, T2, 15)
        emitter.addiu(T3, ZERO, -16)
        emitter.and_(T2, T2, T3)
        emitter.sltu(T1, S3, T2)
        emitter.beqz(T1, "#{tag}_ready")
        emitter.nop
        emitter.move(S3, T2)
        emitter.j("#{tag}_ready")
        emitter.nop

        emitter.label("#{tag}_fiber")
        emitter.li(S3, 1024)
        emitter.label("#{tag}_ready")
      end

      # Emits MIPS O32 -> Citrine trampoline `cexp_<c_symbol>` for an exported top-level Crystal `fun`.
      private def emit_c_export_trampoline(exp : ProfileCExport, emitter : MipsEmitter)
        lbl = "cexp_#{exp.c_symbol}"
        return if emitter.labels.has_key?(lbl)

        plans, _ = compute_o32_arg_plans(exp.param_kinds, false)

        emitter.label(lbl)
        # Spill incoming O32 register args into caller's 16B argument home area [0..12](orig_sp)
        emitter.sw(A0, 0, SP)
        emitter.sw(A1, 4, SP)
        emitter.sw(A2, 8, SP)
        emitter.sw(A3, 12, SP)
        plans.each do |ap|
          if ap.in_fpu
            emitter.swc1(F12, 0, SP) if ap.word_slot == 0
            emitter.swc1(F14, 4, SP) if ap.word_slot == 1
          end
        end

        frame_bytes = 64
        emitter.addiu(SP, SP, -frame_bytes)
        emitter.sw(RA, 60, SP)
        emitter.sw(FP, 56, SP)
        emitter.sw(GP, 52, SP)
        emitter.sw(S0, 48, SP)
        emitter.sw(S1, 44, SP)
        emitter.sw(S2, 40, SP)
        emitter.sw(S3, 36, SP)
        emitter.sw(S4, 32, SP)

        emit_load_citrine_fp_and_caller_bytes("cexp_#{exp.fn_idx}", emitter)
        emitter.move(FP, S0)

        fn_meta = (exp.fn_idx >= 0 && exp.fn_idx < @fns.size) ? @fns[exp.fn_idx] : nil
        callee_regs = fn_meta ? Math.max(fn_meta.num_regs.to_i32, exp.param_kinds.size + 4) : (exp.param_kinds.size + 8)
        callee_bytes = ((callee_regs * 4) + 15) & ~15

        emitter.move(A0, S3)
        emitter.li(A1, callee_bytes)
        emitter.call("Citrine_FrameAdvance")
        emitter.move(S4, V1) # new callee $fp

        # Marshal O32 arguments from [frame_bytes + word_slot*4](SP) into Citrine virtual registers $r0..$r_{N-1}
        plans.each_with_index do |ap, idx|
          src_off = frame_bytes + (ap.word_slot * 4)
          if ap.kind == CAbiPrimKind::Float64
            emitter.lw(A0, src_off, SP)
            emitter.lw(A1, src_off + 4, SP)
            emitter.call("cshim___truncdfsf2")
            emitter.swc1(F0, idx * 4, S4)
          else
            emitter.lw(T0, src_off, SP)
            emit_narrow_c_normalize(T0, ap.kind, emitter)
            emitter.sw(T0, idx * 4, S4)
          end
        end

        emitter.move(FP, S4)
        emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
        emitter.sw(S4, MemoryMap::SPRAM_C_SAVED_FP, T0)

        emitter.jal("fn_#{exp.fn_idx}")
        emitter.nop

        # Restore Citrine frame state before marshaling return value
        emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
        emitter.sw(S0, MemoryMap::SPRAM_C_SAVED_FP, T0)
        emitter.sw(S1, MemoryMap::SPRAM_ACTIVE_REG_END, T0)
        emitter.sw(S2, MemoryMap::SPRAM_OVERFLOW_PTR, T0)

        case exp.ret_kind
        when CAbiPrimKind::Void
          emitter.move(V0, ZERO)
        when CAbiPrimKind::Float32
          emitter.mtc1(V0, F0)
        when CAbiPrimKind::Float64
          emitter.mtc1(V0, F12)
          emitter.call("cshim___extendsfdf2")
        else
          emit_narrow_c_normalize(V0, exp.ret_kind, emitter)
        end

        emitter.lw(S4, 32, SP)
        emitter.lw(S3, 36, SP)
        emitter.lw(S2, 40, SP)
        emitter.lw(S1, 44, SP)
        emitter.lw(S0, 48, SP)
        emitter.lw(GP, 52, SP)
        emitter.lw(FP, 56, SP)
        emitter.lw(RA, 60, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, frame_bytes)
      end

      # Emits 16-slot GC-rooted callback trampoline pool (`ccballoc_<sig_idx>`, `ccbslot_<sig_idx>_0..15`, `ccbinv_<sig_idx>`)
      private def emit_c_callback_pool(sig : ProfileCCallbackSig, emitter : MipsEmitter)
        sig_idx = sig.sig_idx.clamp(0, 63)
        alloc_lbl = "ccballoc_#{sig.sig_idx}"
        return if emitter.labels.has_key?(alloc_lbl)

        slots_base_addr = MemoryMap::C_CALLBACK_PROCS_BASE &+ (sig_idx.to_u32 * 64_u32)
        cursor_addr = MemoryMap::C_CALLBACK_CURSOR_BASE &+ (sig_idx.to_u32 * 4_u32)
        slot0_lbl = "ccbslot_#{sig.sig_idx}_0"
        inv_lbl = "ccbinv_#{sig.sig_idx}"

        # 1. `ccballoc_<sig_idx>(A0 = proc_ptr) -> V0 = O32 function pointer`
        emitter.label(alloc_lbl)
        emitter.bnez(A0, "#{alloc_lbl}_nz")
        emitter.nop
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop

        emitter.label("#{alloc_lbl}_nz")
        # If A0 is already a C-function-pointer wrapper Proc (`func_idx < 0`), unwrap `0(A0)` directly!
        emitter.lw(T0, -4, A0)
        emitter.bgez(T0, "#{alloc_lbl}_managed")
        emitter.nop
        emitter.lw(V0, 0, A0)
        emitter.jr(RA)
        emitter.nop

        emitter.label("#{alloc_lbl}_managed")
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)
        emitter.sw(S0, 24, SP)
        emitter.call("Citrine_PromoteScratchIfNeeded")
        emitter.move(S0, V0) # promoted proc_ptr

        # Idempotent reuse check: if an existing slot holds the exact same proc_ptr (or same stateless fn_idx), reuse it!
        emitter.li(T1, slots_base_addr)
        emitter.lw(T4, -4, S0) # fn_idx
        emitter.lw(T5, 0, S0)  # env_ptr
        emitter.move(T2, ZERO) # slot = 0
        emitter.label("#{alloc_lbl}_scan")
        emitter.sltiu(T3, T2, 16)
        emitter.beqz(T3, "#{alloc_lbl}_new_slot")
        emitter.nop
        emitter.sll(T3, T2, 2)
        emitter.addu(T3, T1, T3)
        emitter.lw(T6, 0, T3)
        emitter.beqz(T6, "#{alloc_lbl}_scan_nxt")
        emitter.nop
        emitter.beq(T6, S0, "#{alloc_lbl}_hit")
        emitter.nop
        emitter.bnez(T5, "#{alloc_lbl}_scan_nxt")
        emitter.nop
        emitter.lw(T7, 0, T6)
        emitter.bnez(T7, "#{alloc_lbl}_scan_nxt")
        emitter.nop
        emitter.lw(T7, -4, T6)
        emitter.beq(T7, T4, "#{alloc_lbl}_hit")
        emitter.nop
        emitter.label("#{alloc_lbl}_scan_nxt")
        emitter.addiu(T2, T2, 1)
        emitter.j("#{alloc_lbl}_scan")
        emitter.nop

        emitter.label("#{alloc_lbl}_new_slot")
        emitter.li(T3, cursor_addr)
        emitter.lw(T2, 0, T3)
        emitter.andi(T2, T2, 15)
        emitter.addiu(T4, T2, 1)
        emitter.andi(T4, T4, 15)
        emitter.sw(T4, 0, T3)
        emitter.sll(T4, T2, 2)
        emitter.addu(T4, T1, T4)
        emitter.sw(S0, 0, T4)

        emitter.label("#{alloc_lbl}_hit")
        emitter.la(V0, slot0_lbl)
        emitter.sll(T2, T2, 4) # 16 bytes (4 MIPS words) per slot stub
        emitter.addu(V0, V0, T2)
        emitter.lw(S0, 24, SP)
        emitter.lw(RA, 28, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 32)

        # 2. 16 fixed 16-byte O32 entry stubs (`ccbslot_<sig_idx>_0` .. `15`)
        16.times do |slot_i|
          emitter.label("ccbslot_#{sig.sig_idx}_#{slot_i}")
          emitter.ori(T0, ZERO, slot_i)
          emitter.j(inv_lbl)
          emitter.nop
          emitter.nop
        end

        # 3. Shared O32 -> `Citrine_ProcCall` dispatcher `ccbinv_<sig_idx>` (`T0 = slot_idx`)
        plans, _ = compute_o32_arg_plans(sig.param_kinds, false)
        argc = sig.param_kinds.size
        args_buf_bytes = ((Math.max(argc, 1) * 4) + 15) & ~15
        save_base = 16 + args_buf_bytes
        frame_bytes = save_base + 48 # 16B-aligned: [0..15] O32 call home, [16..16+args_buf-1] Citrine args, [save_base..] saved regs

        emitter.label(inv_lbl)
        emitter.sw(A0, 0, SP)
        emitter.sw(A1, 4, SP)
        emitter.sw(A2, 8, SP)
        emitter.sw(A3, 12, SP)
        plans.each do |ap|
          if ap.in_fpu
            emitter.swc1(F12, 0, SP) if ap.word_slot == 0
            emitter.swc1(F14, 4, SP) if ap.word_slot == 1
          end
        end

        emitter.addiu(SP, SP, -frame_bytes)
        emitter.sw(RA, save_base + 44, SP)
        emitter.sw(FP, save_base + 40, SP)
        emitter.sw(GP, save_base + 36, SP)
        emitter.sw(S0, save_base + 32, SP)
        emitter.sw(S1, save_base + 28, SP)
        emitter.sw(S2, save_base + 24, SP)
        emitter.sw(S3, save_base + 20, SP)
        emitter.sw(S4, save_base + 16, SP)

        # Load `proc_ptr` into S4 before helper calls clobber T0
        emitter.li(T1, slots_base_addr)
        emitter.sll(T2, T0, 2)
        emitter.addu(T1, T1, T2)
        emitter.lw(S4, 0, T1)

        emit_load_citrine_fp_and_caller_bytes("ccbinv_#{sig.sig_idx}", emitter)
        emitter.move(FP, S0)

        plans.each_with_index do |ap, idx|
          src_off = frame_bytes + (ap.word_slot * 4)
          dst_off = 16 + (idx * 4)
          if ap.kind == CAbiPrimKind::Float64
            emitter.lw(A0, src_off, SP)
            emitter.lw(A1, src_off + 4, SP)
            emitter.call("cshim___truncdfsf2")
            emitter.swc1(F0, dst_off, SP)
          else
            emitter.lw(T1, src_off, SP)
            emit_narrow_c_normalize(T1, ap.kind, emitter)
            emitter.sw(T1, dst_off, SP)
          end
        end

        emitter.move(A0, S4)
        emitter.addiu(A1, SP, 16)
        emitter.li(A2, argc)
        emitter.move(A3, S3)
        emitter.call("Citrine_ProcCall")

        emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
        emitter.sw(S0, MemoryMap::SPRAM_C_SAVED_FP, T0)
        emitter.sw(S1, MemoryMap::SPRAM_ACTIVE_REG_END, T0)
        emitter.sw(S2, MemoryMap::SPRAM_OVERFLOW_PTR, T0)

        case sig.ret_kind
        when CAbiPrimKind::Void
          emitter.move(V0, ZERO)
        when CAbiPrimKind::Float32
          emitter.mtc1(V0, F0)
        when CAbiPrimKind::Float64
          emitter.mtc1(V0, F12)
          emitter.call("cshim___extendsfdf2")
        else
          emit_narrow_c_normalize(V0, sig.ret_kind, emitter)
        end

        emitter.lw(S4, save_base + 16, SP)
        emitter.lw(S3, save_base + 20, SP)
        emitter.lw(S2, save_base + 24, SP)
        emitter.lw(S1, save_base + 28, SP)
        emitter.lw(S0, save_base + 32, SP)
        emitter.lw(GP, save_base + 36, SP)
        emitter.lw(FP, save_base + 40, SP)
        emitter.lw(RA, save_base + 44, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, frame_bytes)
      end

      # Emits `cabi_dispatch_c_proc(A0 = sig_idx, A1 = c_fn_ptr, A2 = args_ptr, A3 = argc) -> V0`
      # so `Proc(T..., R).new(c_fn_ptr).call(...)` invokes C function pointers with full MIPS O32 marshaling!
      private def emit_c_proc_dispatcher(prof : ProgramProfile, emitter : MipsEmitter)
        return if emitter.labels.has_key?("cabi_dispatch_c_proc")

        emitter.label("cabi_dispatch_c_proc")
        emitter.bnez(A1, "cdcp_nz")
        emitter.nop
        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop
        emitter.label("cdcp_nz")

        prof.c_callback_sigs.keys.sort!.each do |sig_idx|
          sig = prof.c_callback_sigs[sig_idx]
          next_lbl = "cdcp_skip_#{sig_idx}"
          emitter.li(T0, sig_idx)
          emitter.bne(A0, T0, next_lbl)
          emitter.nop

          plans, total_words = compute_o32_arg_plans(sig.param_kinds, false)
          arg_area_bytes = ((Math.max(total_words, 4) * 4) + 15) & ~15
          save_base = arg_area_bytes
          frame_bytes = arg_area_bytes + 32

          emitter.addiu(SP, SP, -frame_bytes)
          emitter.sw(RA, save_base + 28, SP)
          emitter.sw(FP, save_base + 24, SP)
          emitter.sw(GP, save_base + 20, SP)
          emitter.sw(S0, save_base + 16, SP) # c_fn_ptr
          emitter.sw(S1, save_base + 12, SP) # args_ptr
          emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
          emitter.lw(T1, MemoryMap::SPRAM_C_SAVED_FP, T0)
          emitter.sw(T1, save_base + 8, SP)
          emitter.sw(FP, MemoryMap::SPRAM_C_SAVED_FP, T0)

          emitter.move(S0, A1)
          emitter.move(S1, A2)

          plans.each_with_index do |ap, idx|
            if ap.kind == CAbiPrimKind::Float64
              emitter.lwc1(F12, idx * 4, S1)
              emitter.call("cshim___extendsfdf2")
              emitter.sw(V0, ap.word_slot * 4, SP)
              emitter.sw(V1, (ap.word_slot + 1) * 4, SP)
            elsif ap.kind == CAbiPrimKind::Int64
              emitter.lw(T0, idx * 4, S1)
              emitter.sra(T1, T0, 31)
              emitter.sw(T0, ap.word_slot * 4, SP)
              emitter.sw(T1, (ap.word_slot + 1) * 4, SP)
            elsif ap.kind == CAbiPrimKind::UInt64
              emitter.lw(T0, idx * 4, S1)
              emitter.sw(T0, ap.word_slot * 4, SP)
              emitter.sw(ZERO, (ap.word_slot + 1) * 4, SP)
            else
              emitter.lw(T0, idx * 4, S1)
              emit_narrow_c_normalize(T0, ap.kind, emitter)
              emitter.sw(T0, ap.word_slot * 4, SP)
            end
          end

          Math.min(total_words, 4).times do |slot|
            emitter.lw(ARG_REGS[slot], slot * 4, SP)
          end
          plans.each do |ap|
            if ap.in_fpu
              emitter.lwc1(F12, 0, SP) if ap.word_slot == 0
              emitter.lwc1(F14, 4, SP) if ap.word_slot == 1
            end
          end

          emitter.move(T9, S0)
          emitter.jalr(T9)
          emitter.nop

          case sig.ret_kind
          when CAbiPrimKind::Void
            emitter.move(V0, ZERO)
          when CAbiPrimKind::Float32
            emitter.mfc1(V0, F0)
          when CAbiPrimKind::Float64
            emitter.move(A0, V0)
            emitter.move(A1, V1)
            emitter.call("cshim___truncdfsf2")
            emitter.mfc1(V0, F0)
          else
            emit_narrow_c_normalize(V0, sig.ret_kind, emitter)
          end

          emitter.lw(T1, save_base + 8, SP)
          emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
          emitter.sw(T1, MemoryMap::SPRAM_C_SAVED_FP, T0)
          emitter.lw(S1, save_base + 12, SP)
          emitter.lw(S0, save_base + 16, SP)
          emitter.lw(GP, save_base + 20, SP)
          emitter.lw(FP, save_base + 24, SP)
          emitter.lw(RA, save_base + 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, frame_bytes)

          emitter.label(next_lbl)
        end

        emitter.move(V0, ZERO)
        emitter.jr(RA)
        emitter.nop
      end
    end
  end
end
