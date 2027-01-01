require "../../runtime/memory_map"

module Citrine
  module ISO
    class RuntimeSubroutines
      # Built-in freestanding PS2 MIPS R5900 C17, C++17, libm, compiler-rt, FixedPoint, and SPU2 ADPCM shims.
      # Emitted on demand when referenced by linked C/C++ ELF objects or direct Crystal `lib` declarations.
      C_SHIM_SYMBOLS = Set{
        # Memory & stdlib
        "malloc", "free", "calloc", "realloc", "aligned_alloc", "posix_memalign",
        "abort", "exit", "abs", "labs", "rand", "srand",
        "atoi", "atol", "atof", "strtol", "strtoul", "strtoll", "strtoull", "strtof", "strtod",
        "qsort", "bsearch", "__errno_location",
        # String & raw memory
        "memcpy", "memmove", "memset", "memcmp", "memchr",
        "strlen", "strcpy", "strncpy", "strcat", "strncat",
        "strcmp", "strncmp", "strchr", "strrchr", "strstr",
        # Formatted & FILE* I/O (EE console / memory buffer / VFS)
        "__citrine_stdio_stream",
        "fopen", "fclose", "fread", "fwrite", "fseek", "ftell", "rewind", "fflush", "feof", "ferror",
        "fgetc", "fputc", "fgets", "fputs",
        "vsnprintf", "snprintf", "sprintf", "printf", "fprintf", "vfprintf", "fscanf", "sscanf",
        "puts", "putchar",
        # Single-precision libm (MIPS O32 hard-float: $f12/$f14 -> $f0)
        "sinf", "cosf", "tanf", "asinf", "acosf", "atanf", "atan2f",
        "sqrtf", "cbrtf", "hypotf", "fabsf", "copysignf",
        "truncf", "floorf", "ceilf", "roundf", "fmodf", "remainderf",
        "fmaf", "fminf", "fmaxf",
        "log2f", "logf", "log10f", "exp2f", "expf", "powf", "ldexpf", "frexpf",
        # Double-precision libm (MIPS O32 +single-float: {$a0,$a1}/{$a2,$a3} -> {$v0,$v1})
        "sin", "cos", "tan", "asin", "acos", "atan", "atan2",
        "sqrt", "cbrt", "hypot", "fabs", "copysign",
        "trunc", "floor", "ceil", "round", "fmod", "remainder",
        "fma", "fmin", "fmax",
        "log2", "log", "log10", "exp2", "exp", "pow", "ldexp",
        # Freestanding C++17 ABI
        "_Znwj", "_Znaj", "_ZdlPv", "_ZdaPv", "_ZdlPvj", "_ZdaPvj",
        "__cxa_pure_virtual", "__cxa_atexit",
        "__cxa_guard_acquire", "__cxa_guard_release", "__cxa_guard_abort",
        # Single-precision compiler-rt fallbacks (if -fno-finite-math-only is passed on R5900)
        "__addsf3", "__subsf3", "__mulsf3", "__divsf3",
        "__unordsf2", "__eqsf2", "__nesf2", "__ltsf2", "__lesf2", "__gtsf2", "__gesf2",
        # LLVM compiler-rt soft-float binary64 (`double`)
        "__extendsfdf2", "__truncdfsf2", "__negdf2",
        "__adddf3", "__subdf3", "__muldf3", "__divdf3",
        "__floatsidf", "__floatunsidf", "__fixdfsi", "__fixunsdfsi",
        "__eqdf2", "__nedf2", "__ltdf2", "__ledf2", "__gtdf2", "__gedf2", "__unorddf2",
        # LLVM compiler-rt 64-bit integer (`int64_t` / `uint64_t`)
        "__muldi3", "__udivdi3", "__umoddi3", "__divdi3", "__moddi3",
        "__ashldi3", "__lshrdi3", "__ashrdi3",
        # Single-core PS2 R5900 C11 / Clang `__atomic_*` & `__sync_*` libcalls (no `ll`/`sc` on R5900)
        "__sync_synchronize",
        "__atomic_load_1", "__atomic_load_2", "__atomic_load_4", "__atomic_load_8",
        "__atomic_store_1", "__atomic_store_2", "__atomic_store_4", "__atomic_store_8",
        "__atomic_exchange_1", "__atomic_exchange_2", "__atomic_exchange_4", "__atomic_exchange_8",
        "__atomic_compare_exchange_1", "__atomic_compare_exchange_2",
        "__atomic_compare_exchange_4", "__atomic_compare_exchange_8",
        "__atomic_fetch_add_1", "__atomic_fetch_add_2", "__atomic_fetch_add_4", "__atomic_fetch_add_8",
        "__atomic_fetch_sub_1", "__atomic_fetch_sub_2", "__atomic_fetch_sub_4", "__atomic_fetch_sub_8",
        "__atomic_fetch_or_1", "__atomic_fetch_or_2", "__atomic_fetch_or_4", "__atomic_fetch_or_8",
        "__atomic_fetch_and_1", "__atomic_fetch_and_2", "__atomic_fetch_and_4", "__atomic_fetch_and_8",
        "__atomic_fetch_xor_1", "__atomic_fetch_xor_2", "__atomic_fetch_xor_4", "__atomic_fetch_xor_8",
      }

      C_SHIM_DATA_SYMBOLS = {
        "__dso_handle" => Citrine::Runtime::MemoryMap::C_RUNTIME_DSO_ADDR,
        "errno"        => Citrine::Runtime::MemoryMap::C_RUNTIME_ERRNO_ADDR,
      }

      def self.provides_c_shim?(c_sym : String) : Bool
        C_SHIM_SYMBOLS.includes?(c_sym) || C_SHIM_DATA_SYMBOLS.has_key?(c_sym)
      end

      def self.c_shim_data_addr(c_sym : String) : UInt32?
        C_SHIM_DATA_SYMBOLS[c_sym]?
      end

      def self.c_shim_label(c_sym : String) : String
        "cshim_#{c_sym}"
      end

      def self.resolve_c_runtime_shim_owner(label : String) : String?
        return label if label == "Citrine_FixedDiv16" || label == "Citrine_EncodeAdpcmBlocks"
        return label if label == "cshim___udivmoddi4_core" || label == "cshim___cmpdf2_core"
        if label.starts_with?("cshim_")
          sym = label[6..]
          return label if C_SHIM_SYMBOLS.includes?(sym)
        end
        nil
      end

      # Helper for double-precision 1-arg wrapper: trunc($a0:$a1) -> F12 -> cshim_<f32_fn> -> extend(F0) -> $v0:$v1
      private def self.emit_df_unary_via_sf(emitter : MipsEmitter, sf_shim : String)
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)
        emitter.call("cshim___truncdfsf2")
        emitter.mov_s(F12, F0)
        emitter.call(sf_shim)
        emitter.mov_s(F12, F0)
        emitter.call("cshim___extendsfdf2")
        emitter.lw(RA, 28, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 32)
      end

      # Helper for double-precision 2-arg wrapper: trunc($a0:$a1)->F12, trunc($a2:$a3)->F14 -> sf_shim -> extend(F0)->$v0:$v1
      private def self.emit_df_binary_via_sf(emitter : MipsEmitter, sf_shim : String)
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)
        emitter.sw(S0, 24, SP)
        emitter.sw(S1, 20, SP)
        emitter.sw(S2, 16, SP)
        emitter.move(S0, A2)
        emitter.move(S1, A3)
        emitter.call("cshim___truncdfsf2")
        emitter.mfc1(S2, F0)
        emitter.move(A0, S0)
        emitter.move(A1, S1)
        emitter.call("cshim___truncdfsf2")
        emitter.mov_s(F14, F0)
        emitter.mtc1(S2, F12)
        emitter.call(sf_shim)
        emitter.mov_s(F12, F0)
        emitter.call("cshim___extendsfdf2")
        emitter.lw(S2, 16, SP)
        emitter.lw(S1, 20, SP)
        emitter.lw(S0, 24, SP)
        emitter.lw(RA, 28, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 32)
      end

      def self.emit_c_runtime_shim_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
        when "Citrine_FixedDiv16"
          # Exact signed Q16.16 hardware integer divider: ((a.to_i64 << 16) / b.to_i64).to_i32
          # Inputs: A0 = a_q16, A1 = b_q16 -> V0 = result_q16
          emitter.bnez(A1, "fdiv16_nz")
          emitter.nop
          emitter.bltz(A0, "fdiv16_sat_neg")
          emitter.nop
          emitter.lui(V0, 0x7FFF)
          emitter.ori(V0, V0, 0xFFFF)
          emitter.jr(RA)
          emitter.nop

          emitter.label("fdiv16_nz")
          emitter.xor_(T4, A0, A1) # T4[31] = sign of quotient
          emitter.move(T0, A0)
          emitter.bgez(T0, "fdiv16_a_pos")
          emitter.nop
          emitter.subu(T0, ZERO, T0)
          emitter.label("fdiv16_a_pos")
          emitter.move(T1, A1)
          emitter.bgez(T1, "fdiv16_b_pos")
          emitter.nop
          emitter.subu(T1, ZERO, T1)
          emitter.label("fdiv16_b_pos")

          emitter.srl(T2, T0, 16) # hi32 of (|a| << 16)
          emitter.sll(T3, T0, 16) # lo32 of (|a| << 16)
          emitter.sltu(T5, T2, T1)
          emitter.beqz(T5, "fdiv16_ovf")
          emitter.nop

          emitter.ori(T5, ZERO, 32)
          emitter.label("fdiv16_loop")
          emitter.srl(T6, T2, 31) # carry out of rem
          emitter.sll(T2, T2, 1)
          emitter.srl(T7, T3, 31)
          emitter.or_(T2, T2, T7)
          emitter.sll(T3, T3, 1)
          emitter.bnez(T6, "fdiv16_sub")
          emitter.nop
          emitter.sltu(T7, T2, T1)
          emitter.bnez(T7, "fdiv16_nosub")
          emitter.nop
          emitter.label("fdiv16_sub")
          emitter.subu(T2, T2, T1)
          emitter.ori(T3, T3, 1)
          emitter.label("fdiv16_nosub")
          emitter.addiu(T5, T5, -1)
          emitter.bgtz(T5, "fdiv16_loop")
          emitter.nop

          emitter.move(V0, T3)
          emitter.bgez(T4, "fdiv16_ret")
          emitter.nop
          emitter.subu(V0, ZERO, V0)
          emitter.label("fdiv16_ret")
          emitter.jr(RA)
          emitter.nop

          emitter.label("fdiv16_ovf")
          emitter.bltz(T4, "fdiv16_sat_neg")
          emitter.nop
          emitter.lui(V0, 0x7FFF)
          emitter.ori(V0, V0, 0xFFFF)
          emitter.jr(RA)
          emitter.nop
          emitter.label("fdiv16_sat_neg")
          emitter.lui(V0, 0x8000)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_EncodeAdpcmBlocks"
          # Encodes `num_blocks` (28 Int16 PCM samples/block) into 16B Sony SPU2 ADPCM blocks (Filter 1).
          # A0 = pcm_ptr (Int16*), A1 = num_blocks, A2 = stride_samples, A3 = loop_flag,
          # 16(SP) = out_ptr (UInt8*), 20(SP) = hist_ptr (Int32* [hist1], optional) -> V0 = num_blocks
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # pcm_cursor
          emitter.sw(S1, 36, SP) # blocks_rem
          emitter.sw(S2, 32, SP) # byte_stride (stride * 2)
          emitter.sw(S3, 28, SP) # loop_flag
          emitter.sw(S4, 24, SP) # out_cursor
          emitter.sw(S5, 20, SP) # hist_ptr
          emitter.sw(S6, 16, SP) # h1 (running predictor sample)
          emitter.sw(S7, 12, SP) # total_blocks

          emitter.blez(A1, "adp_zero_ret")
          emitter.nop
          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.move(S7, A1)
          emitter.bgtz(A2, "adp_str_ok")
          emitter.nop
          emitter.ori(A2, ZERO, 1)
          emitter.label("adp_str_ok")
          emitter.sll(S2, A2, 1)
          emitter.andi(S3, A3, 0xFF)
          emitter.lw(S4, 64, SP) # caller 16(SP) = out_ptr
          emitter.lw(S5, 68, SP) # caller 20(SP) = hist_ptr
          emitter.move(S6, ZERO)
          emitter.beqz(S5, "adp_blk_loop")
          emitter.nop
          emitter.lw(S6, 0, S5)

          emitter.label("adp_blk_loop")
          emitter.blez(S1, "adp_done")
          emitter.nop

          # Pass 1: find peak residual |s[i] - ((prev * 60 + 32) >> 6)| across 28 samples
          emitter.move(T0, S0)   # sample ptr
          emitter.move(T1, S6)   # sim_prev = h1
          emitter.move(T2, ZERO) # max_err = 0
          emitter.ori(T3, ZERO, 28)
          emitter.label("adp_p1_loop")
          emitter.lh(T4, 0, T0) # s
          emitter.sll(T5, T1, 6)
          emitter.sll(T6, T1, 2)
          emitter.subu(T5, T5, T6) # prev * 60
          emitter.addiu(T5, T5, 32)
          emitter.sra(T5, T5, 6)   # pred
          emitter.subu(T6, T4, T5) # diff
          emitter.bgez(T6, "adp_p1_abs")
          emitter.nop
          emitter.subu(T6, ZERO, T6)
          emitter.label("adp_p1_abs")
          emitter.slt(T7, T2, T6)
          emitter.beqz(T7, "adp_p1_nxt")
          emitter.nop
          emitter.move(T2, T6)
          emitter.label("adp_p1_nxt")
          emitter.move(T1, T4)
          emitter.addu(T0, T0, S2)
          emitter.addiu(T3, T3, -1)
          emitter.bgtz(T3, "adp_p1_loop")
          emitter.nop

          # Choose shift in 0..12: start at shift = 12, decrement while (max_err >> (12 - shift)) > 6
          emitter.ori(T8, ZERO, 12) # T8 = shift
          emitter.label("adp_sh_loop")
          emitter.blez(T8, "adp_sh_ok")
          emitter.nop
          emitter.ori(T5, ZERO, 12)
          emitter.subu(T5, T5, T8) # step_shift = 12 - shift
          emitter.srav(T6, T2, T5)
          emitter.slti(T7, T6, 7) # <= 6?
          emitter.bnez(T7, "adp_sh_ok")
          emitter.nop
          emitter.addiu(T8, T8, -1)
          emitter.j("adp_sh_loop")
          emitter.nop

          emitter.label("adp_sh_ok")
          # Write 2-byte Sony ADPCM header: byte[0] = 0x10 | shift (Filter 1), byte[1] = loop_flag
          emitter.ori(T5, T8, 0x10)
          emitter.sb(T5, 0, S4)
          emitter.sb(S3, 1, S4)
          emitter.addiu(S4, S4, 2)

          # Pass 2: quantize 14 pairs (28 samples) with exact SPU2 hardware feedback into S6 (h1)
          emitter.ori(T5, ZERO, 12)
          emitter.subu(T9, T5, T8) # T9 = step_shift = 12 - shift
          emitter.ori(T3, ZERO, 14)

          emitter.label("adp_p2_pair")
          # --- Even sample (low nibble) ---
          emitter.lh(T4, 0, S0)
          emitter.addu(S0, S0, S2)
          emitter.sll(T5, S6, 6)
          emitter.sll(T6, S6, 2)
          emitter.subu(T5, T5, T6)
          emitter.addiu(T5, T5, 32)
          emitter.sra(T5, T5, 6)   # pred
          emitter.subu(T6, T4, T5) # diff
          emitter.beqz(T9, "adp_q0_nosh")
          emitter.nop
          emitter.ori(T7, ZERO, 1)
          emitter.addiu(T0, T9, -1)
          emitter.sllv(T7, T7, T0)
          emitter.addu(T6, T6, T7)
          emitter.srav(T6, T6, T9)
          emitter.label("adp_q0_nosh")
          emitter.slti(T7, T6, -8)
          emitter.beqz(T7, "adp_q0_min_ok")
          emitter.nop
          emitter.addiu(T6, ZERO, -8)
          emitter.label("adp_q0_min_ok")
          emitter.slti(T7, T6, 8)
          emitter.bnez(T7, "adp_q0_max_ok")
          emitter.nop
          emitter.ori(T6, ZERO, 7)
          emitter.label("adp_q0_max_ok")
          emitter.sll(T7, T6, 12)
          emitter.srav(T7, T7, T8)
          emitter.addu(S6, T5, T7) # rec = pred + ((nib << 12) >> shift)
          emitter.li(T0, -32768)
          emitter.slt(T7, S6, T0)
          emitter.beqz(T7, "adp_r0_lo")
          emitter.nop
          emitter.move(S6, T0)
          emitter.label("adp_r0_lo")
          emitter.li(T0, 32767)
          emitter.slt(T7, T0, S6)
          emitter.beqz(T7, "adp_r0_hi")
          emitter.nop
          emitter.move(S6, T0)
          emitter.label("adp_r0_hi")
          emitter.andi(T1, T6, 0x0F) # T1 = low nibble

          # --- Odd sample (high nibble) ---
          emitter.lh(T4, 0, S0)
          emitter.addu(S0, S0, S2)
          emitter.sll(T5, S6, 6)
          emitter.sll(T6, S6, 2)
          emitter.subu(T5, T5, T6)
          emitter.addiu(T5, T5, 32)
          emitter.sra(T5, T5, 6)
          emitter.subu(T6, T4, T5)
          emitter.beqz(T9, "adp_q1_nosh")
          emitter.nop
          emitter.ori(T7, ZERO, 1)
          emitter.addiu(T0, T9, -1)
          emitter.sllv(T7, T7, T0)
          emitter.addu(T6, T6, T7)
          emitter.srav(T6, T6, T9)
          emitter.label("adp_q1_nosh")
          emitter.slti(T7, T6, -8)
          emitter.beqz(T7, "adp_q1_min_ok")
          emitter.nop
          emitter.addiu(T6, ZERO, -8)
          emitter.label("adp_q1_min_ok")
          emitter.slti(T7, T6, 8)
          emitter.bnez(T7, "adp_q1_max_ok")
          emitter.nop
          emitter.ori(T6, ZERO, 7)
          emitter.label("adp_q1_max_ok")
          emitter.sll(T7, T6, 12)
          emitter.srav(T7, T7, T8)
          emitter.addu(S6, T5, T7)
          emitter.li(T0, -32768)
          emitter.slt(T7, S6, T0)
          emitter.beqz(T7, "adp_r1_lo")
          emitter.nop
          emitter.move(S6, T0)
          emitter.label("adp_r1_lo")
          emitter.li(T0, 32767)
          emitter.slt(T7, T0, S6)
          emitter.beqz(T7, "adp_r1_hi")
          emitter.nop
          emitter.move(S6, T0)
          emitter.label("adp_r1_hi")
          emitter.andi(T6, T6, 0x0F)
          emitter.sll(T6, T6, 4)
          emitter.or_(T1, T1, T6)
          emitter.sb(T1, 0, S4)
          emitter.addiu(S4, S4, 1)

          emitter.addiu(T3, T3, -1)
          emitter.bgtz(T3, "adp_p2_pair")
          emitter.nop

          emitter.addiu(S1, S1, -1)
          emitter.j("adp_blk_loop")
          emitter.nop

          emitter.label("adp_done")
          emitter.beqz(S5, "adp_ret_ok")
          emitter.nop
          emitter.sw(S6, 0, S5)
          emitter.label("adp_ret_ok")
          emitter.move(V0, S7)
          emitter.j("adp_epilogue")
          emitter.nop

          emitter.label("adp_zero_ret")
          emitter.move(V0, ZERO)
          emitter.label("adp_epilogue")
          emitter.lw(S7, 12, SP)
          emitter.lw(S6, 16, SP)
          emitter.lw(S5, 20, SP)
          emitter.lw(S4, 24, SP)
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)

          # =====================================================================
          # Memory & C++ Operator New/Delete Shims
          # =====================================================================
        when "cshim_malloc"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.move(S0, A0)
          emitter.bgtz(S0, "csm_sz_ok")
          emitter.nop
          emitter.ori(S0, ZERO, 16)
          emitter.label("csm_sz_ok")
          emitter.move(A0, S0)
          emitter.li(A1, (FLAG_NO_SCAN | FLAG_EXPLICIT_MALLOC | Citrine::Runtime::ObjectLayout::FLAG_C_PINNED | 0xF008_u32))
          emitter.call("Citrine_HeapAlloc")
          emitter.sw(S0, -4, V0)
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(T1, MM::SPRAM_EXPLICIT_ALLOCS, T0)
          emitter.addiu(T1, T1, 1)
          emitter.sw(T1, MM::SPRAM_EXPLICIT_ALLOCS, T0)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim__Znwj", "cshim__Znaj"
          emitter.jump("cshim_malloc")
          emitter.nop
        when "cshim_free"
          emitter.beqz(A0, "csf_null")
          emitter.nop
          emitter.andi(T0, A0, 0xF)
          emitter.bnez(T0, "csf_direct")
          emitter.nop
          emitter.lw(T1, -16, A0)
          emitter.li(T2, Citrine::Runtime::ObjectLayout::MAGIC_ALIGNED_FWD)
          emitter.bne(T1, T2, "csf_direct")
          emitter.nop
          emitter.sw(ZERO, -16, A0)
          emitter.lw(A0, -12, A0) # unwrap base cshim_malloc raw_ptr
          emitter.label("csf_direct")
          emitter.jump("Citrine_PointerFree")
          emitter.nop
          emitter.label("csf_null")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim__ZdlPv", "cshim__ZdaPv", "cshim__ZdlPvj", "cshim__ZdaPvj"
          emitter.jump("cshim_free")
          emitter.nop
        when "cshim_aligned_alloc" # A0 = alignment, A1 = size -> V0 = aligned_ptr
          emitter.sltiu(T0, A0, 17)
          emitter.beqz(T0, "csaa_over16")
          emitter.nop
          emitter.move(A0, A1)
          emitter.jump("cshim_malloc")
          emitter.nop

          emitter.label("csaa_over16")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP) # power-of-2 alignment >= 32
          emitter.sw(S1, 20, SP) # requested size

          # Round alignment up to next power of 2 >= 32
          emitter.ori(S0, ZERO, 32)
          emitter.label("csaa_pow2")
          emitter.sltu(T0, S0, A0)
          emitter.beqz(T0, "csaa_pow2_ok")
          emitter.nop
          emitter.sll(S0, S0, 1)
          emitter.j("csaa_pow2")
          emitter.nop

          emitter.label("csaa_pow2_ok")
          emitter.move(S1, A1)
          emitter.bgtz(S1, "csaa_sz_ok")
          emitter.nop
          emitter.ori(S1, ZERO, 16)
          emitter.label("csaa_sz_ok")
          emitter.addu(A0, S1, S0)
          emitter.call("cshim_malloc")
          emitter.beqz(V0, "csaa_ret")
          emitter.nop
          emitter.addu(T0, V0, S0)
          emitter.addiu(T1, S0, -1)
          emitter.nor(T1, T1, ZERO)
          emitter.and_(T2, T0, T1) # aligned_ptr >= raw_ptr + 16
          emitter.li(T3, Citrine::Runtime::ObjectLayout::MAGIC_ALIGNED_FWD)
          emitter.sw(T3, -16, T2)
          emitter.sw(V0, -12, T2) # raw_ptr
          emitter.sw(S0, -8, T2)  # alignment
          emitter.sw(S1, -4, T2)  # requested size
          emitter.move(V0, T2)

          emitter.label("csaa_ret")
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_posix_memalign" # A0 = void **memptr, A1 = alignment, A2 = size -> V0 = 0 / EINVAL / ENOMEM
          emitter.bnez(A0, "cspma_ptr_ok")
          emitter.nop
          emitter.ori(V0, ZERO, 22) # EINVAL
          emitter.jr(RA)
          emitter.nop
          emitter.label("cspma_ptr_ok")
          emitter.sltiu(T0, A1, 4)
          emitter.beqz(T0, "cspma_chk_p2")
          emitter.nop
          emitter.ori(V0, ZERO, 22)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cspma_chk_p2")
          emitter.addiu(T0, A1, -1)
          emitter.and_(T0, A1, T0)
          emitter.beqz(T0, "cspma_do")
          emitter.nop
          emitter.ori(V0, ZERO, 22)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cspma_do")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.move(S0, A0)
          emitter.move(A0, A1)
          emitter.move(A1, A2)
          emitter.call("cshim_aligned_alloc")
          emitter.bnez(V0, "cspma_ok")
          emitter.nop
          emitter.ori(V0, ZERO, 12) # ENOMEM
          emitter.j("cspma_ret")
          emitter.nop
          emitter.label("cspma_ok")
          emitter.sw(V0, 0, S0)
          emitter.move(V0, ZERO)
          emitter.label("cspma_ret")
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_calloc" # A0 = nmemb, A1 = size -> V0 = zeroed ptr
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.multu(A0, A1)
          emitter.mflo(S0)
          emitter.move(A0, S0)
          emitter.call("cshim_malloc")
          emitter.beqz(V0, "csc_done")
          emitter.nop
          emitter.move(T0, V0)
          emitter.move(T1, S0)
          emitter.label("csc_zloop")
          emitter.blez(T1, "csc_done")
          emitter.nop
          emitter.sb(ZERO, 0, T0)
          emitter.addiu(T0, T0, 1)
          emitter.addiu(T1, T1, -1)
          emitter.j("csc_zloop")
          emitter.nop
          emitter.label("csc_done")
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_realloc" # A0 = ptr, A1 = new_size -> V0 = new_ptr
          emitter.bnez(A0, "csr_has_ptr")
          emitter.nop
          emitter.move(A0, A1)
          emitter.jump("cshim_malloc")
          emitter.nop
          emitter.label("csr_has_ptr")
          emitter.bgtz(A1, "csr_grow")
          emitter.nop
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.call("cshim_free")
          emitter.move(V0, ZERO)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)

          emitter.label("csr_grow")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP) # old_ptr
          emitter.sw(S1, 20, SP) # new_size
          emitter.sw(S2, 16, SP) # new_ptr
          emitter.move(S0, A0)
          emitter.move(S1, A1)
          # If S0 is a forwarded >16B aligned_alloc chunk, skip in-place check (-12(S0) is raw_ptr)
          emitter.andi(T0, S0, 0xF)
          emitter.bnez(T0, "csr_alloc_new")
          emitter.nop
          emitter.lw(T0, -16, S0)
          emitter.li(T1, Citrine::Runtime::ObjectLayout::MAGIC_ALIGNED_FWD)
          emitter.beq(T0, T1, "csr_alloc_new")
          emitter.nop
          # Fast in-place check if existing 16B-aligned payload_bytes (-12(S0)) >= S1
          emitter.lw(T0, -12, S0)
          emitter.sltu(T1, T0, S1)
          emitter.bnez(T1, "csr_alloc_new")
          emitter.nop
          emitter.sw(S1, -4, S0)
          emitter.move(V0, S0)
          emitter.j("csr_ret")
          emitter.nop

          emitter.label("csr_alloc_new")
          emitter.move(A0, S1)
          emitter.call("cshim_malloc")
          emitter.move(S2, V0)
          emitter.beqz(S2, "csr_ret")
          emitter.nop
          emitter.lw(A2, -4, S0) # old requested size
          emitter.sltu(T0, S1, A2)
          emitter.beqz(T0, "csr_do_cpy")
          emitter.nop
          emitter.move(A2, S1)
          emitter.label("csr_do_cpy")
          emitter.move(A0, S2)
          emitter.move(A1, S0)
          emitter.call("cshim_memcpy")
          emitter.move(A0, S0)
          emitter.call("cshim_free")
          emitter.move(V0, S2)
          emitter.label("csr_ret")
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim___errno_location"
          emitter.li(V0, MM::C_RUNTIME_ERRNO_ADDR)
          emitter.jr(RA)
          emitter.nop
        when "cshim_abort"
          emitter.jump("cs_abort_after")
          emitter.nop
          emitter.label("cs_abort_msg")
          emitter.emit_string("C abort() called\n")
          emitter.label("cs_abort_after")
          emitter.la(A0, "cs_abort_msg")
          emitter.jump("citrine_vm_panic")
          emitter.nop
        when "cshim_exit"
          emitter.jump("frame_loop")
          emitter.nop
        when "cshim_abs", "cshim_labs"
          emitter.move(V0, A0)
          emitter.bgez(V0, "cs_abs_ok_#{sname}")
          emitter.nop
          emitter.subu(V0, ZERO, V0)
          emitter.label("cs_abs_ok_#{sname}")
          emitter.jr(RA)
          emitter.nop
        when "cshim_srand"
          emitter.li(T0, MM::C_RUNTIME_RAND_SEED_ADDR)
          emitter.bnez(A0, "cssrnd_store")
          emitter.nop
          emitter.ori(A0, ZERO, 1)
          emitter.label("cssrnd_store")
          emitter.sw(A0, 0, T0)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim_rand"
          emitter.li(T0, MM::C_RUNTIME_RAND_SEED_ADDR)
          emitter.lw(T1, 0, T0)
          emitter.bnez(T1, "csrnd_xsh")
          emitter.nop
          emitter.li(T1, 0x12345678_u32)
          emitter.label("csrnd_xsh")
          emitter.sll(T2, T1, 13)
          emitter.xor_(T1, T1, T2)
          emitter.srl(T2, T1, 17)
          emitter.xor_(T1, T1, T2)
          emitter.sll(T2, T1, 5)
          emitter.xor_(T1, T1, T2)
          emitter.sw(T1, 0, T0)
          emitter.lui(T2, 0x7FFF)
          emitter.ori(T2, T2, 0xFFFF)
          emitter.and_(V0, T1, T2)
          emitter.jr(RA)
          emitter.nop

          # =====================================================================
          # Freestanding C++17 ABI Guards
          # =====================================================================
        when "cshim___cxa_pure_virtual"
          emitter.jump("cs_pv_after")
          emitter.nop
          emitter.label("cs_pv_msg")
          emitter.emit_string("Pure virtual C++ function called\n")
          emitter.label("cs_pv_after")
          emitter.la(A0, "cs_pv_msg")
          emitter.jump("citrine_vm_panic")
          emitter.nop
        when "cshim___cxa_atexit"
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim___cxa_guard_acquire"
          emitter.lbu(T0, 0, A0)
          emitter.sltiu(V0, T0, 1)
          emitter.jr(RA)
          emitter.nop
        when "cshim___cxa_guard_release"
          emitter.ori(T0, ZERO, 1)
          emitter.sb(T0, 0, A0)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim___cxa_guard_abort"
          emitter.sb(ZERO, 0, A0)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop

          # =====================================================================
          # Raw Memory & C-String Operations
          # =====================================================================
        when "cshim_memcpy"
          emitter.move(V0, A0)
          emitter.blez(A2, "csmcp_done")
          emitter.nop
          emitter.or_(T0, A0, A1)
          emitter.andi(T0, T0, 3)
          emitter.bnez(T0, "csmcp_byte")
          emitter.nop
          emitter.label("csmcp_word")
          emitter.sltiu(T1, A2, 4)
          emitter.bnez(T1, "csmcp_byte")
          emitter.nop
          emitter.lw(T2, 0, A1)
          emitter.sw(T2, 0, A0)
          emitter.addiu(A0, A0, 4)
          emitter.addiu(A1, A1, 4)
          emitter.addiu(A2, A2, -4)
          emitter.j("csmcp_word")
          emitter.nop
          emitter.label("csmcp_byte")
          emitter.blez(A2, "csmcp_done")
          emitter.nop
          emitter.lbu(T2, 0, A1)
          emitter.sb(T2, 0, A0)
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A1, A1, 1)
          emitter.addiu(A2, A2, -1)
          emitter.j("csmcp_byte")
          emitter.nop
          emitter.label("csmcp_done")
          emitter.jr(RA)
          emitter.nop
        when "cshim_memmove"
          emitter.move(V0, A0)
          emitter.blez(A2, "csmmv_done")
          emitter.nop
          emitter.beq(A0, A1, "csmmv_done")
          emitter.nop
          emitter.sltu(T0, A0, A1)
          emitter.beqz(T0, "csmmv_bwd_init")
          emitter.nop
          emitter.label("csmmv_fwd")
          emitter.blez(A2, "csmmv_done")
          emitter.nop
          emitter.lbu(T1, 0, A1)
          emitter.sb(T1, 0, A0)
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A1, A1, 1)
          emitter.addiu(A2, A2, -1)
          emitter.j("csmmv_fwd")
          emitter.nop
          emitter.label("csmmv_bwd_init")
          emitter.addu(A0, A0, A2)
          emitter.addu(A1, A1, A2)
          emitter.label("csmmv_bwd")
          emitter.blez(A2, "csmmv_done")
          emitter.nop
          emitter.addiu(A0, A0, -1)
          emitter.addiu(A1, A1, -1)
          emitter.lbu(T1, 0, A1)
          emitter.sb(T1, 0, A0)
          emitter.addiu(A2, A2, -1)
          emitter.j("csmmv_bwd")
          emitter.nop
          emitter.label("csmmv_done")
          emitter.jr(RA)
          emitter.nop
        when "cshim_memset"
          emitter.move(V0, A0)
          emitter.andi(T0, A1, 0xFF)
          emitter.label("csmst_loop")
          emitter.blez(A2, "csmst_done")
          emitter.nop
          emitter.sb(T0, 0, A0)
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A2, A2, -1)
          emitter.j("csmst_loop")
          emitter.nop
          emitter.label("csmst_done")
          emitter.jr(RA)
          emitter.nop
        when "cshim_memcmp"
          emitter.label("csmcmp_loop")
          emitter.blez(A2, "csmcmp_eq")
          emitter.nop
          emitter.lbu(T0, 0, A0)
          emitter.lbu(T1, 0, A1)
          emitter.bne(T0, T1, "csmcmp_diff")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A1, A1, 1)
          emitter.addiu(A2, A2, -1)
          emitter.j("csmcmp_loop")
          emitter.nop
          emitter.label("csmcmp_diff")
          emitter.subu(V0, T0, T1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csmcmp_eq")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim_memchr"
          emitter.andi(T1, A1, 0xFF)
          emitter.label("csmchr_loop")
          emitter.blez(A2, "csmchr_none")
          emitter.nop
          emitter.lbu(T0, 0, A0)
          emitter.beq(T0, T1, "csmchr_hit")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A2, A2, -1)
          emitter.j("csmchr_loop")
          emitter.nop
          emitter.label("csmchr_hit")
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csmchr_none")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim_strlen"
          emitter.move(T0, A0)
          emitter.label("csslen_loop")
          emitter.lbu(T1, 0, T0)
          emitter.beqz(T1, "csslen_done")
          emitter.nop
          emitter.addiu(T0, T0, 1)
          emitter.j("csslen_loop")
          emitter.nop
          emitter.label("csslen_done")
          emitter.subu(V0, T0, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim_strcpy"
          emitter.move(V0, A0)
          emitter.label("csscpy_loop")
          emitter.lbu(T0, 0, A1)
          emitter.sb(T0, 0, A0)
          emitter.beqz(T0, "csscpy_done")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A1, A1, 1)
          emitter.j("csscpy_loop")
          emitter.nop
          emitter.label("csscpy_done")
          emitter.jr(RA)
          emitter.nop
        when "cshim_strncpy"
          emitter.move(V0, A0)
          emitter.label("cssncpy_loop")
          emitter.blez(A2, "cssncpy_done")
          emitter.nop
          emitter.lbu(T0, 0, A1)
          emitter.sb(T0, 0, A0)
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A2, A2, -1)
          emitter.beqz(T0, "cssncpy_pad")
          emitter.nop
          emitter.addiu(A1, A1, 1)
          emitter.j("cssncpy_loop")
          emitter.nop
          emitter.label("cssncpy_pad")
          emitter.blez(A2, "cssncpy_done")
          emitter.nop
          emitter.sb(ZERO, 0, A0)
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A2, A2, -1)
          emitter.j("cssncpy_pad")
          emitter.nop
          emitter.label("cssncpy_done")
          emitter.jr(RA)
          emitter.nop
        when "cshim_strcat"
          emitter.move(V0, A0)
          emitter.label("csscat_find")
          emitter.lbu(T0, 0, A0)
          emitter.beqz(T0, "csscat_cpy")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.j("csscat_find")
          emitter.nop
          emitter.label("csscat_cpy")
          emitter.lbu(T0, 0, A1)
          emitter.sb(T0, 0, A0)
          emitter.beqz(T0, "csscat_done")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A1, A1, 1)
          emitter.j("csscat_cpy")
          emitter.nop
          emitter.label("csscat_done")
          emitter.jr(RA)
          emitter.nop
        when "cshim_strncat"
          emitter.move(V0, A0)
          emitter.label("cssncat_find")
          emitter.lbu(T0, 0, A0)
          emitter.beqz(T0, "cssncat_cpy")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.j("cssncat_find")
          emitter.nop
          emitter.label("cssncat_cpy")
          emitter.blez(A2, "cssncat_term")
          emitter.nop
          emitter.lbu(T0, 0, A1)
          emitter.beqz(T0, "cssncat_term")
          emitter.nop
          emitter.sb(T0, 0, A0)
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A1, A1, 1)
          emitter.addiu(A2, A2, -1)
          emitter.j("cssncat_cpy")
          emitter.nop
          emitter.label("cssncat_term")
          emitter.sb(ZERO, 0, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim_strcmp"
          emitter.label("csscmp_loop")
          emitter.lbu(T0, 0, A0)
          emitter.lbu(T1, 0, A1)
          emitter.bne(T0, T1, "csscmp_diff")
          emitter.nop
          emitter.beqz(T0, "csscmp_eq")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A1, A1, 1)
          emitter.j("csscmp_loop")
          emitter.nop
          emitter.label("csscmp_diff")
          emitter.subu(V0, T0, T1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csscmp_eq")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim_strncmp"
          emitter.label("cssncmp_loop")
          emitter.blez(A2, "cssncmp_eq")
          emitter.nop
          emitter.lbu(T0, 0, A0)
          emitter.lbu(T1, 0, A1)
          emitter.bne(T0, T1, "cssncmp_diff")
          emitter.nop
          emitter.beqz(T0, "cssncmp_eq")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A1, A1, 1)
          emitter.addiu(A2, A2, -1)
          emitter.j("cssncmp_loop")
          emitter.nop
          emitter.label("cssncmp_diff")
          emitter.subu(V0, T0, T1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cssncmp_eq")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim_strchr"
          emitter.andi(T1, A1, 0xFF)
          emitter.label("csschr_loop")
          emitter.lbu(T0, 0, A0)
          emitter.beq(T0, T1, "csschr_hit")
          emitter.nop
          emitter.beqz(T0, "csschr_none")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.j("csschr_loop")
          emitter.nop
          emitter.label("csschr_hit")
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csschr_none")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim_strrchr"
          emitter.andi(T1, A1, 0xFF)
          emitter.move(V0, ZERO)
          emitter.label("cssrchr_loop")
          emitter.lbu(T0, 0, A0)
          emitter.bne(T0, T1, "cssrchr_nxt")
          emitter.nop
          emitter.move(V0, A0)
          emitter.label("cssrchr_nxt")
          emitter.beqz(T0, "cssrchr_done")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.j("cssrchr_loop")
          emitter.nop
          emitter.label("cssrchr_done")
          emitter.jr(RA)
          emitter.nop
        when "cshim_strstr"
          emitter.lbu(T0, 0, A1)
          emitter.bnez(T0, "cssstr_outer")
          emitter.nop
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cssstr_outer")
          emitter.lbu(T0, 0, A0)
          emitter.beqz(T0, "cssstr_none")
          emitter.nop
          emitter.move(T1, A0)
          emitter.move(T2, A1)
          emitter.label("cssstr_inner")
          emitter.lbu(T3, 0, T2)
          emitter.beqz(T3, "cssstr_hit")
          emitter.nop
          emitter.lbu(T4, 0, T1)
          emitter.bne(T3, T4, "cssstr_adv")
          emitter.nop
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T2, T2, 1)
          emitter.j("cssstr_inner")
          emitter.nop
          emitter.label("cssstr_adv")
          emitter.addiu(A0, A0, 1)
          emitter.j("cssstr_outer")
          emitter.nop
          emitter.label("cssstr_hit")
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cssstr_none")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop

          # =====================================================================
          # String-to-Integer Parsing & Sorting / Searching (`atoi`, `strtol`, `qsort`, `bsearch`)
          # =====================================================================
        when "cshim_atoi", "cshim_atol"
          emitter.move(A1, ZERO)
          emitter.ori(A2, ZERO, 10)
          emitter.jump("cshim_strtol")
          emitter.nop
        when "cshim_strtol", "cshim_strtoul"
          # A0 = nptr, A1 = endptr, A2 = base -> V0 = parsed integer
          emitter.move(T0, A0)
          emitter.label("csstl_ws_#{sname}")
          emitter.lbu(T1, 0, T0)
          emitter.ori(T2, ZERO, 32)
          emitter.beq(T1, T2, "csstl_ws_adv_#{sname}")
          emitter.nop
          emitter.addiu(T2, T1, -9)
          emitter.sltiu(T2, T2, 5) # \t..\r
          emitter.beqz(T2, "csstl_sign_#{sname}")
          emitter.nop
          emitter.label("csstl_ws_adv_#{sname}")
          emitter.addiu(T0, T0, 1)
          emitter.j("csstl_ws_#{sname}")
          emitter.nop

          emitter.label("csstl_sign_#{sname}")
          emitter.move(T3, ZERO)    # neg = 0
          emitter.ori(T2, ZERO, 45) # '-'
          emitter.bne(T1, T2, "csstl_chk_plus_#{sname}")
          emitter.nop
          emitter.ori(T3, ZERO, 1)
          emitter.addiu(T0, T0, 1)
          emitter.j("csstl_base_#{sname}")
          emitter.nop
          emitter.label("csstl_chk_plus_#{sname}")
          emitter.ori(T2, ZERO, 43) # '+'
          emitter.bne(T1, T2, "csstl_base_#{sname}")
          emitter.nop
          emitter.addiu(T0, T0, 1)

          emitter.label("csstl_base_#{sname}")
          emitter.move(T4, A2) # base
          emitter.bnez(T4, "csstl_chk_hex_#{sname}")
          emitter.nop
          emitter.ori(T4, ZERO, 10)
          emitter.lbu(T1, 0, T0)
          emitter.ori(T2, ZERO, 48) # '0'
          emitter.bne(T1, T2, "csstl_parse_#{sname}")
          emitter.nop
          emitter.lbu(T1, 1, T0)
          emitter.ori(T2, T1, 0x20)
          emitter.ori(T5, ZERO, 120) # 'x'
          emitter.bne(T2, T5, "csstl_oct_#{sname}")
          emitter.nop
          emitter.ori(T4, ZERO, 16)
          emitter.addiu(T0, T0, 2)
          emitter.j("csstl_parse_#{sname}")
          emitter.nop
          emitter.label("csstl_oct_#{sname}")
          emitter.ori(T4, ZERO, 8)
          emitter.j("csstl_parse_#{sname}")
          emitter.nop

          emitter.label("csstl_chk_hex_#{sname}")
          emitter.ori(T2, ZERO, 16)
          emitter.bne(T4, T2, "csstl_parse_#{sname}")
          emitter.nop
          emitter.lbu(T1, 0, T0)
          emitter.ori(T2, ZERO, 48)
          emitter.bne(T1, T2, "csstl_parse_#{sname}")
          emitter.nop
          emitter.lbu(T1, 1, T0)
          emitter.ori(T2, T1, 0x20)
          emitter.ori(T5, ZERO, 120)
          emitter.bne(T2, T5, "csstl_parse_#{sname}")
          emitter.nop
          emitter.addiu(T0, T0, 2)

          emitter.label("csstl_parse_#{sname}")
          emitter.move(V0, ZERO)
          emitter.move(T6, ZERO) # digits = 0
          emitter.label("csstl_dloop_#{sname}")
          emitter.lbu(T1, 0, T0)
          emitter.addiu(T2, T1, -48)
          emitter.sltiu(T5, T2, 10)
          emitter.bnez(T5, "csstl_chk_b_#{sname}")
          emitter.nop
          emitter.ori(T2, T1, 0x20)
          emitter.addiu(T2, T2, -87) # 'a' -> 10
          emitter.sltiu(T5, T2, 10)
          emitter.bnez(T5, "csstl_end_#{sname}")
          emitter.nop
          emitter.label("csstl_chk_b_#{sname}")
          emitter.sltu(T5, T2, T4)
          emitter.beqz(T5, "csstl_end_#{sname}")
          emitter.nop
          emitter.multu(V0, T4)
          emitter.mflo(V0)
          emitter.addu(V0, V0, T2)
          emitter.addiu(T0, T0, 1)
          emitter.addiu(T6, T6, 1)
          emitter.j("csstl_dloop_#{sname}")
          emitter.nop

          emitter.label("csstl_end_#{sname}")
          emitter.beqz(A1, "csstl_apply_neg_#{sname}")
          emitter.nop
          emitter.bnez(T6, "csstl_st_end_#{sname}")
          emitter.nop
          emitter.move(T0, A0)
          emitter.label("csstl_st_end_#{sname}")
          emitter.sw(T0, 0, A1)
          emitter.label("csstl_apply_neg_#{sname}")
          emitter.beqz(T3, "csstl_ret_#{sname}")
          emitter.nop
          emitter.subu(V0, ZERO, V0)
          emitter.label("csstl_ret_#{sname}")
          emitter.jr(RA)
          emitter.nop
        when "cshim_strtoll", "cshim_strtoull"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.call(sname == "cshim_strtoll" ? "cshim_strtol" : "cshim_strtoul")
          if sname == "cshim_strtoll"
            emitter.sra(V1, V0, 31)
          else
            emitter.move(V1, ZERO)
          end
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_strtof"
          # Fast freestanding strtof(const char *nptr, char **endptr) -> $f0
          emitter.move(T0, A0)
          emitter.label("csstf_ws")
          emitter.lbu(T1, 0, T0)
          emitter.ori(T2, ZERO, 32)
          emitter.beq(T1, T2, "csstf_ws_adv")
          emitter.nop
          emitter.addiu(T2, T1, -9)
          emitter.sltiu(T2, T2, 5)
          emitter.beqz(T2, "csstf_sign")
          emitter.nop
          emitter.label("csstf_ws_adv")
          emitter.addiu(T0, T0, 1)
          emitter.j("csstf_ws")
          emitter.nop

          emitter.label("csstf_sign")
          emitter.move(T3, ZERO) # neg
          emitter.ori(T2, ZERO, 45)
          emitter.bne(T1, T2, "csstf_plus")
          emitter.nop
          emitter.ori(T3, ZERO, 1)
          emitter.addiu(T0, T0, 1)
          emitter.j("csstf_int")
          emitter.nop
          emitter.label("csstf_plus")
          emitter.ori(T2, ZERO, 43)
          emitter.bne(T1, T2, "csstf_int")
          emitter.nop
          emitter.addiu(T0, T0, 1)

          emitter.label("csstf_int")
          emitter.mtc1(ZERO, F0)
          emitter.li(T4, 0x41200000_u32) # 10.0f
          emitter.mtc1(T4, F1)
          emitter.move(T6, ZERO) # digits
          emitter.label("csstf_iloop")
          emitter.lbu(T1, 0, T0)
          emitter.addiu(T2, T1, -48)
          emitter.sltiu(T5, T2, 10)
          emitter.beqz(T5, "csstf_dot")
          emitter.nop
          emitter.mul_s(F0, F0, F1)
          emitter.mtc1(T2, F2)
          emitter.cvt_s_w(F2, F2)
          emitter.add_s(F0, F0, F2)
          emitter.addiu(T0, T0, 1)
          emitter.addiu(T6, T6, 1)
          emitter.j("csstf_iloop")
          emitter.nop

          emitter.label("csstf_dot")
          emitter.ori(T2, ZERO, 46) # '.'
          emitter.bne(T1, T2, "csstf_done")
          emitter.nop
          emitter.addiu(T0, T0, 1)
          emitter.li(T4, 0x3DCCCCCD_u32) # 0.1f
          emitter.mtc1(T4, F3)
          emitter.mov_s(F4, F3)
          emitter.label("csstf_floop")
          emitter.lbu(T1, 0, T0)
          emitter.addiu(T2, T1, -48)
          emitter.sltiu(T5, T2, 10)
          emitter.beqz(T5, "csstf_done")
          emitter.nop
          emitter.mtc1(T2, F2)
          emitter.cvt_s_w(F2, F2)
          emitter.mul_s(F2, F2, F4)
          emitter.add_s(F0, F0, F2)
          emitter.mul_s(F4, F4, F3)
          emitter.addiu(T0, T0, 1)
          emitter.addiu(T6, T6, 1)
          emitter.j("csstf_floop")
          emitter.nop

          emitter.label("csstf_done")
          emitter.beqz(A1, "csstf_neg")
          emitter.nop
          emitter.bnez(T6, "csstf_st")
          emitter.nop
          emitter.move(T0, A0)
          emitter.label("csstf_st")
          emitter.sw(T0, 0, A1)
          emitter.label("csstf_neg")
          emitter.beqz(T3, "csstf_ret")
          emitter.nop
          emitter.neg_s(F0, F0)
          emitter.label("csstf_ret")
          emitter.jr(RA)
          emitter.nop
        when "cshim_strtod"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.call("cshim_strtof")
          emitter.mov_s(F12, F0)
          emitter.call("cshim___extendsfdf2")
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_atof"
          emitter.move(A1, ZERO)
          emitter.jump("cshim_strtod")
          emitter.nop
        when "cshim_qsort"
          # Non-recursive Knuth Shellsort (`gap = gap * 3 + 1`): zero stack explosion, arbitrary element stride!
          # A0 = base, A1 = nmemb, A2 = size, A3 = compar
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # base
          emitter.sw(S1, 36, SP) # nmemb
          emitter.sw(S2, 32, SP) # size
          emitter.sw(S3, 28, SP) # compar
          emitter.sw(S4, 24, SP) # gap
          emitter.sw(S5, 20, SP) # i
          emitter.sw(S6, 16, SP) # j

          emitter.sltiu(T0, A1, 2)
          emitter.bnez(T0, "csqs_done")
          emitter.nop
          emitter.blez(A2, "csqs_done")
          emitter.nop
          emitter.beqz(A3, "csqs_done")
          emitter.nop

          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.move(S2, A2)
          emitter.move(S3, A3)

          # Compute largest Knuth gap < nmemb / 3 + 1
          emitter.ori(S4, ZERO, 1)
          emitter.ori(T1, ZERO, 3)
          emitter.divu(S1, T1)
          emitter.mflo(T2)
          emitter.label("csqs_gap_up")
          emitter.sltu(T0, S4, T2)
          emitter.beqz(T0, "csqs_gap_loop")
          emitter.nop
          emitter.sll(T3, S4, 1)
          emitter.addu(S4, T3, S4)
          emitter.addiu(S4, S4, 1)
          emitter.j("csqs_gap_up")
          emitter.nop

          emitter.label("csqs_gap_loop")
          emitter.blez(S4, "csqs_done")
          emitter.nop
          emitter.move(S5, S4) # i = gap
          emitter.label("csqs_i_loop")
          emitter.sltu(T0, S5, S1)
          emitter.beqz(T0, "csqs_next_gap")
          emitter.nop
          emitter.move(S6, S5) # j = i
          emitter.label("csqs_j_loop")
          emitter.sltu(T0, S6, S4) # j < gap?
          emitter.bnez(T0, "csqs_next_i")
          emitter.nop
          emitter.subu(T1, S6, S4) # j - gap
          emitter.multu(T1, S2)
          emitter.mflo(T1)
          emitter.addu(A0, S0, T1) # ptr_a = base + (j - gap) * size
          emitter.multu(S6, S2)
          emitter.mflo(T2)
          emitter.addu(A1, S0, T2) # ptr_b = base + j * size
          emitter.move(T9, S3)
          emitter.jalr(T9)
          emitter.nop
          emitter.blez(V0, "csqs_next_i") # already <= 0 -> sorted!
          emitter.nop

          # Swap S2 bytes between base + (j - gap)*size and base + j*size
          emitter.subu(T1, S6, S4)
          emitter.multu(T1, S2)
          emitter.mflo(T1)
          emitter.addu(T1, S0, T1)
          emitter.multu(S6, S2)
          emitter.mflo(T2)
          emitter.addu(T2, S0, T2)
          emitter.move(T3, S2)
          emitter.label("csqs_swap_b")
          emitter.blez(T3, "csqs_swap_done")
          emitter.nop
          emitter.lbu(T4, 0, T1)
          emitter.lbu(T5, 0, T2)
          emitter.sb(T5, 0, T1)
          emitter.sb(T4, 0, T2)
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T2, T2, 1)
          emitter.addiu(T3, T3, -1)
          emitter.j("csqs_swap_b")
          emitter.nop
          emitter.label("csqs_swap_done")
          emitter.subu(S6, S6, S4)
          emitter.j("csqs_j_loop")
          emitter.nop

          emitter.label("csqs_next_i")
          emitter.addiu(S5, S5, 1)
          emitter.j("csqs_i_loop")
          emitter.nop

          emitter.label("csqs_next_gap")
          emitter.ori(T1, ZERO, 3)
          emitter.divu(S4, T1)
          emitter.mflo(S4)
          emitter.j("csqs_gap_loop")
          emitter.nop

          emitter.label("csqs_done")
          emitter.move(V0, ZERO)
          emitter.lw(S6, 16, SP)
          emitter.lw(S5, 20, SP)
          emitter.lw(S4, 24, SP)
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "cshim_bsearch"
          # A0 = key, A1 = base, A2 = nmemb, A3 = size, 16(SP) = compar -> V0 = match_ptr or 0
          emitter.addiu(SP, SP, -64)
          emitter.sw(RA, 60, SP)
          emitter.sw(S0, 56, SP) # key
          emitter.sw(S1, 52, SP) # base
          emitter.sw(S2, 48, SP) # lo
          emitter.sw(S3, 44, SP) # hi (exclusive)
          emitter.sw(S4, 40, SP) # size
          emitter.sw(S5, 36, SP) # compar
          emitter.sw(S6, 32, SP) # mid_ptr
          emitter.sw(S7, 28, SP) # mid_idx (kept out of 0..15(SP) O32 arg home slots!)

          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.move(S2, ZERO)
          emitter.move(S3, A2)
          emitter.move(S4, A3)
          emitter.lw(S5, 80, SP) # caller 16(SP)

          emitter.label("csbs_loop")
          emitter.sltu(T0, S2, S3)
          emitter.beqz(T0, "csbs_none")
          emitter.nop
          emitter.addu(S7, S2, S3)
          emitter.srl(S7, S7, 1) # mid
          emitter.multu(S7, S4)
          emitter.mflo(T2)
          emitter.addu(S6, S1, T2)
          emitter.move(A0, S0)
          emitter.move(A1, S6)
          emitter.move(T9, S5)
          emitter.jalr(T9)
          emitter.nop
          emitter.beqz(V0, "csbs_hit")
          emitter.nop
          emitter.bltz(V0, "csbs_left")
          emitter.nop
          emitter.addiu(S2, S7, 1)
          emitter.j("csbs_loop")
          emitter.nop
          emitter.label("csbs_left")
          emitter.move(S3, S7)
          emitter.j("csbs_loop")
          emitter.nop
          emitter.label("csbs_hit")
          emitter.move(V0, S6)
          emitter.j("csbs_ret")
          emitter.nop
          emitter.label("csbs_none")
          emitter.move(V0, ZERO)
          emitter.label("csbs_ret")
          emitter.lw(S7, 28, SP)
          emitter.lw(S6, 32, SP)
          emitter.lw(S5, 36, SP)
          emitter.lw(S4, 40, SP)
          emitter.lw(S3, 44, SP)
          emitter.lw(S2, 48, SP)
          emitter.lw(S1, 52, SP)
          emitter.lw(S0, 56, SP)
          emitter.lw(RA, 60, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 64)

          # =====================================================================
          # Formatted & FILE* Output / Input (`puts`, `putchar`, `stdio` streams, `vsnprintf`, `printf`, `fprintf`)
          # =====================================================================
        when "cshim___citrine_stdio_stream"
          emitter.andi(T0, A0, 3)
          emitter.sll(T0, T0, 4)
          emitter.li(V0, MM::C_RUNTIME_STDIO_BASE_ADDR)
          emitter.addu(V0, V0, T0)
          emitter.jr(RA)
          emitter.nop
        when "cshim_fopen"
          # Freestanding PS2 environment: return NULL cleanly (errno = ENOENT) when host filesystem is absent
          emitter.li(T0, MM::C_RUNTIME_ERRNO_ADDR)
          emitter.ori(T1, ZERO, 2) # ENOENT
          emitter.sw(T1, 0, T0)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim_fclose", "cshim_fflush", "cshim_feof", "cshim_ferror"
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim_rewind"
          emitter.jr(RA)
          emitter.nop
        when "cshim_fseek", "cshim_ftell", "cshim_fgetc", "cshim_fscanf", "cshim_sscanf"
          emitter.li(V0, -1)
          emitter.jr(RA)
          emitter.nop
        when "cshim_fgets"
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim_fread"
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim_fwrite" # A0 = ptr, A1 = size, A2 = nmemb, A3 = stream -> V0 = nmemb on stdout/stderr, 0 otherwise
          emitter.beqz(A3, "csfw_zero")
          emitter.nop
          emitter.multu(A1, A2)
          emitter.mflo(T0) # total_bytes
          emitter.lui(T8, 0x1000)
          emitter.ori(T8, T8, 0xf180)
          emitter.move(T1, A0)
          emitter.label("csfw_loop")
          emitter.blez(T0, "csfw_ok")
          emitter.nop
          emitter.lbu(T2, 0, T1)
          emitter.sb(T2, 0, T8)
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T0, T0, -1)
          emitter.j("csfw_loop")
          emitter.nop
          emitter.label("csfw_ok")
          emitter.move(V0, A2)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csfw_zero")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim_fputc"
          emitter.jump("cshim_putchar")
          emitter.nop
        when "cshim_fputs" # A0 = s, A1 = stream
          emitter.jump("cshim_puts")
          emitter.nop
        when "cshim_vfprintf" # A0 = stream, A1 = fmt, A2 = va_list
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.move(A3, A2)
          emitter.move(A2, A1)
          emitter.li(A0, MM::C_RUNTIME_FMT_BUF_ADDR)
          emitter.ori(A1, ZERO, 1020)
          emitter.call("cshim_vsnprintf")
          emitter.move(S0, V0)
          emitter.li(A0, MM::C_RUNTIME_FMT_BUF_ADDR)
          emitter.call("debug_puts")
          emitter.move(V0, S0)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_fprintf" # A0 = stream, A1 = fmt, ...
          emitter.sw(A2, 8, SP)
          emitter.sw(A3, 12, SP)
          emitter.addiu(A2, SP, 8)
          emitter.jump("cshim_vfprintf")
          emitter.nop
        when "cshim_puts"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.call("debug_puts")
          emitter.ori(V0, ZERO, 1)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_putchar"
          emitter.lui(T8, 0x1000)
          emitter.ori(T8, T8, 0xf180)
          emitter.andi(V0, A0, 0xFF)
          emitter.sb(V0, 0, T8)
          emitter.jr(RA)
          emitter.nop
        when "cshim_snprintf"
          # Spill variadic arg3 (A3) into caller's O32 home slot 12(SP) so [12(SP), 16(SP), ...] forms flat va_list!
          emitter.sw(A3, 12, SP)
          emitter.addiu(A3, SP, 12)
          emitter.jump("cshim_vsnprintf")
          emitter.nop
        when "cshim_sprintf"
          # sprintf(buf, fmt, ...): spill A2, A3 to 8(SP), 12(SP); call vsnprintf(buf, 0x7FFFFFFF, fmt, SP + 8)
          emitter.sw(A2, 8, SP)
          emitter.sw(A3, 12, SP)
          emitter.move(A2, A1)
          emitter.lui(A1, 0x7FFF)
          emitter.ori(A1, A1, 0xFFFF)
          emitter.addiu(A3, SP, 8)
          emitter.jump("cshim_vsnprintf")
          emitter.nop
        when "cshim_printf"
          # printf(fmt, ...): spill A1, A2, A3 to 4..12(SP); format into C_RUNTIME_FMT_BUF_ADDR; debug_puts
          emitter.sw(A1, 4, SP)
          emitter.sw(A2, 8, SP)
          emitter.sw(A3, 12, SP)
          emitter.addiu(T0, SP, 4)
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.move(A2, A0)
          emitter.li(A0, MM::C_RUNTIME_FMT_BUF_ADDR)
          emitter.ori(A1, ZERO, 1020)
          emitter.move(A3, T0)
          emitter.call("cshim_vsnprintf")
          emitter.move(S0, V0)
          emitter.li(A0, MM::C_RUNTIME_FMT_BUF_ADDR)
          emitter.call("debug_puts")
          emitter.move(V0, S0)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_vsnprintf"
          # Compact freestanding vsnprintf supporting %d, %i, %u, %x, %X, %p, %s, %c, %f, %ld, %lu, %lld, %% + width/0-pad/.prec
          # A0 = out_buf, A1 = max_size, A2 = fmt, A3 = va_ptr -> V0 = total_chars_generated
          emitter.addiu(SP, SP, -64)
          emitter.sw(RA, 60, SP)
          emitter.sw(S0, 56, SP) # out_buf
          emitter.sw(S1, 52, SP) # cap = (max_size > 0 ? max_size - 1 : -1)
          emitter.sw(S2, 48, SP) # fmt_ptr
          emitter.sw(S3, 44, SP) # va_ptr
          emitter.sw(S4, 40, SP) # written_count
          emitter.sw(S5, 36, SP) # pad_char (' ' or '0')
          emitter.sw(S6, 32, SP) # width
          emitter.sw(S7, 28, SP) # precision (-1 if unset)

          emitter.move(S0, A0)
          emitter.addiu(S1, A1, -1)
          emitter.bgtz(A1, "csvsn_cap_ok")
          emitter.nop
          emitter.li(S1, -1)
          emitter.label("csvsn_cap_ok")
          emitter.move(S2, A2)
          emitter.move(S3, A3)
          emitter.move(S4, ZERO)
          emitter.beqz(S2, "csvsn_finish")
          emitter.nop

          emitter.label("csvsn_loop")
          emitter.lbu(T0, 0, S2)
          emitter.beqz(T0, "csvsn_finish")
          emitter.nop
          emitter.addiu(S2, S2, 1)
          emitter.ori(T1, ZERO, 37) # '%'
          emitter.beq(T0, T1, "csvsn_spec")
          emitter.nop

          # Emit literal char T0
          emitter.slt(T2, S4, S1)
          emitter.beqz(T2, "csvsn_lit_cnt")
          emitter.nop
          emitter.beqz(S0, "csvsn_lit_cnt")
          emitter.nop
          emitter.addu(T3, S0, S4)
          emitter.sb(T0, 0, T3)
          emitter.label("csvsn_lit_cnt")
          emitter.addiu(S4, S4, 1)
          emitter.j("csvsn_loop")
          emitter.nop

          emitter.label("csvsn_spec")
          emitter.ori(S5, ZERO, 32) # ' '
          emitter.move(S6, ZERO)    # width = 0
          emitter.li(S7, -1)        # prec = -1

          # Optional '-' or '0' flag
          emitter.label("csvsn_flags")
          emitter.lbu(T0, 0, S2)
          emitter.ori(T1, ZERO, 48) # '0'
          emitter.bne(T0, T1, "csvsn_chk_minus")
          emitter.nop
          emitter.ori(S5, ZERO, 48)
          emitter.addiu(S2, S2, 1)
          emitter.j("csvsn_flags")
          emitter.nop
          emitter.label("csvsn_chk_minus")
          emitter.ori(T1, ZERO, 45) # '-'
          emitter.beq(T0, T1, "csvsn_skip_flag")
          emitter.nop
          emitter.ori(T1, ZERO, 43) # '+'
          emitter.bne(T0, T1, "csvsn_width")
          emitter.nop
          emitter.label("csvsn_skip_flag")
          emitter.addiu(S2, S2, 1)
          emitter.j("csvsn_flags")
          emitter.nop

          emitter.label("csvsn_width")
          emitter.lbu(T0, 0, S2)
          emitter.addiu(T1, T0, -48)
          emitter.sltiu(T2, T1, 10)
          emitter.beqz(T2, "csvsn_prec_dot")
          emitter.nop
          emitter.ori(T3, ZERO, 10)
          emitter.multu(S6, T3)
          emitter.mflo(S6)
          emitter.addu(S6, S6, T1)
          emitter.addiu(S2, S2, 1)
          emitter.j("csvsn_width")
          emitter.nop

          emitter.label("csvsn_prec_dot")
          emitter.ori(T1, ZERO, 46) # '.'
          emitter.bne(T0, T1, "csvsn_len_mod")
          emitter.nop
          emitter.addiu(S2, S2, 1)
          emitter.move(S7, ZERO)
          emitter.label("csvsn_prec_loop")
          emitter.lbu(T0, 0, S2)
          emitter.addiu(T1, T0, -48)
          emitter.sltiu(T2, T1, 10)
          emitter.beqz(T2, "csvsn_len_mod")
          emitter.nop
          emitter.ori(T3, ZERO, 10)
          emitter.multu(S7, T3)
          emitter.mflo(S7)
          emitter.addu(S7, S7, T1)
          emitter.addiu(S2, S2, 1)
          emitter.j("csvsn_prec_loop")
          emitter.nop

          # Skip 'l', 'll', 'z', 'h', 'hh' length modifiers (track 'll' in 24(SP))
          emitter.label("csvsn_len_mod")
          emitter.sw(ZERO, 24, SP)
          emitter.label("csvsn_len_loop")
          emitter.lbu(T0, 0, S2)
          emitter.ori(T1, ZERO, 108) # 'l'
          emitter.bne(T0, T1, "csvsn_chk_z")
          emitter.nop
          emitter.lw(T2, 24, SP)
          emitter.addiu(T2, T2, 1)
          emitter.sw(T2, 24, SP)
          emitter.addiu(S2, S2, 1)
          emitter.j("csvsn_len_loop")
          emitter.nop
          emitter.label("csvsn_chk_z")
          emitter.ori(T1, ZERO, 122) # 'z'
          emitter.beq(T0, T1, "csvsn_adv_mod")
          emitter.nop
          emitter.ori(T1, ZERO, 104) # 'h'
          emitter.bne(T0, T1, "csvsn_conv")
          emitter.nop
          emitter.label("csvsn_adv_mod")
          emitter.addiu(S2, S2, 1)
          emitter.j("csvsn_len_loop")
          emitter.nop

          emitter.label("csvsn_conv")
          emitter.lbu(T0, 0, S2)
          emitter.beqz(T0, "csvsn_finish")
          emitter.nop
          emitter.addiu(S2, S2, 1)

          # '%%'
          emitter.ori(T1, ZERO, 37)
          emitter.bne(T0, T1, "csvsn_chk_c")
          emitter.nop
          emitter.slt(T2, S4, S1)
          emitter.beqz(T2, "csvsn_pct_c")
          emitter.nop
          emitter.beqz(S0, "csvsn_pct_c")
          emitter.nop
          emitter.addu(T3, S0, S4)
          emitter.sb(T1, 0, T3)
          emitter.label("csvsn_pct_c")
          emitter.addiu(S4, S4, 1)
          emitter.j("csvsn_loop")
          emitter.nop

          # '%c'
          emitter.label("csvsn_chk_c")
          emitter.ori(T1, ZERO, 99)
          emitter.bne(T0, T1, "csvsn_chk_s")
          emitter.nop
          emitter.lw(T4, 0, S3)
          emitter.addiu(S3, S3, 4)
          emitter.slt(T2, S4, S1)
          emitter.beqz(T2, "csvsn_c_cnt")
          emitter.nop
          emitter.beqz(S0, "csvsn_c_cnt")
          emitter.nop
          emitter.addu(T3, S0, S4)
          emitter.sb(T4, 0, T3)
          emitter.label("csvsn_c_cnt")
          emitter.addiu(S4, S4, 1)
          emitter.j("csvsn_loop")
          emitter.nop

          # '%s'
          emitter.label("csvsn_chk_s")
          emitter.ori(T1, ZERO, 115)
          emitter.bne(T0, T1, "csvsn_chk_f")
          emitter.nop
          emitter.lw(T4, 0, S3)
          emitter.addiu(S3, S3, 4)
          emitter.bnez(T4, "csvsn_s_loop")
          emitter.nop
          emitter.j("csvsn_s_null_after")
          emitter.nop
          emitter.label("csvsn_s_null")
          emitter.emit_string("(null)")
          emitter.label("csvsn_s_null_after")
          emitter.la(T4, "csvsn_s_null")
          emitter.label("csvsn_s_loop")
          emitter.beqz(S7, "csvsn_loop")
          emitter.nop
          emitter.lbu(T5, 0, T4)
          emitter.beqz(T5, "csvsn_loop")
          emitter.nop
          emitter.slt(T2, S4, S1)
          emitter.beqz(T2, "csvsn_s_cnt")
          emitter.nop
          emitter.beqz(S0, "csvsn_s_cnt")
          emitter.nop
          emitter.addu(T3, S0, S4)
          emitter.sb(T5, 0, T3)
          emitter.label("csvsn_s_cnt")
          emitter.addiu(S4, S4, 1)
          emitter.addiu(T4, T4, 1)
          emitter.bltz(S7, "csvsn_s_loop")
          emitter.nop
          emitter.addiu(S7, S7, -1)
          emitter.j("csvsn_s_loop")
          emitter.nop

          # '%f' / '%g' (variadic float is promoted to 8B-aligned IEEE-754 double in MIPS O32!)
          emitter.label("csvsn_chk_f")
          emitter.ori(T1, ZERO, 102) # 'f'
          emitter.beq(T0, T1, "csvsn_do_f")
          emitter.nop
          emitter.ori(T1, ZERO, 103) # 'g'
          emitter.bne(T0, T1, "csvsn_int")
          emitter.nop
          emitter.label("csvsn_do_f")
          emitter.addiu(S3, S3, 7)
          emitter.addiu(T2, ZERO, -8)
          emitter.and_(S3, S3, T2)
          emitter.lw(A0, 0, S3)
          emitter.lw(A1, 4, S3)
          emitter.addiu(S3, S3, 8)
          emitter.call("cshim___truncdfsf2") # F0 = float32
          emitter.mfc1(T4, F0)
          emitter.bgez(T4, "csvsn_f_pos")
          emitter.nop
          emitter.lui(T5, 0x7FFF)
          emitter.ori(T5, T5, 0xFFFF)
          emitter.and_(T4, T4, T5)
          emitter.mtc1(T4, F0)
          emitter.ori(T5, ZERO, 45) # '-'
          emitter.slt(T2, S4, S1)
          emitter.beqz(T2, "csvsn_f_neg_c")
          emitter.nop
          emitter.beqz(S0, "csvsn_f_neg_c")
          emitter.nop
          emitter.addu(T3, S0, S4)
          emitter.sb(T5, 0, T3)
          emitter.label("csvsn_f_neg_c")
          emitter.addiu(S4, S4, 1)
          emitter.label("csvsn_f_pos")
          emitter.bgez(S7, "csvsn_f_pr_ok")
          emitter.nop
          emitter.ori(S7, ZERO, 3) # default 3 decimal places
          emitter.label("csvsn_f_pr_ok")
          emitter.cvt_w_s(F1, F0)
          emitter.mfc1(T4, F1) # integer part
          emitter.cvt_s_w(F2, F1)
          emitter.sub_s(F3, F0, F2) # fractional part in [0, 1)
          # Scale fractional part by 10^prec (up to 6)
          emitter.ori(T6, ZERO, 1)
          emitter.move(T7, S7)
          emitter.ori(T8, ZERO, 10)
          emitter.label("csvsn_f_pow10")
          emitter.blez(T7, "csvsn_f_scaled")
          emitter.nop
          emitter.multu(T6, T8)
          emitter.mflo(T6)
          emitter.addiu(T7, T7, -1)
          emitter.j("csvsn_f_pow10")
          emitter.nop
          emitter.label("csvsn_f_scaled")
          emitter.mtc1(T6, F4)
          emitter.cvt_s_w(F4, F4)
          emitter.mul_s(F3, F3, F4)
          emitter.li(T8, 0x3F000000_u32) # 0.5f rounding
          emitter.mtc1(T8, F5)
          emitter.add_s(F3, F3, F5)
          emitter.cvt_w_s(F3, F3)
          emitter.mfc1(T5, F3) # rounded frac int
          emitter.sltu(T8, T5, T6)
          emitter.bnez(T8, "csvsn_f_emit_ip")
          emitter.nop
          emitter.subu(T5, T5, T6)
          emitter.addiu(T4, T4, 1)
          emitter.label("csvsn_f_emit_ip")
          emitter.sw(T5, 20, SP) # save frac_int
          # Format integer part T4 into scratch 0..15(SP)
          emitter.addiu(T1, SP, 0)
          emitter.move(T2, ZERO)
          emitter.ori(T8, ZERO, 10)
          emitter.label("csvsn_fi_loop")
          emitter.divu(T4, T8)
          emitter.mfhi(T9)
          emitter.mflo(T4)
          emitter.addiu(T9, T9, 48)
          emitter.addu(T3, T1, T2)
          emitter.sb(T9, 0, T3)
          emitter.addiu(T2, T2, 1)
          emitter.bnez(T4, "csvsn_fi_loop")
          emitter.nop
          emitter.label("csvsn_fi_out")
          emitter.addiu(T2, T2, -1)
          emitter.bltz(T2, "csvsn_f_dot")
          emitter.nop
          emitter.addu(T3, T1, T2)
          emitter.lbu(T9, 0, T3)
          emitter.slt(T8, S4, S1)
          emitter.beqz(T8, "csvsn_fi_cnt")
          emitter.nop
          emitter.beqz(S0, "csvsn_fi_cnt")
          emitter.nop
          emitter.addu(T3, S0, S4)
          emitter.sb(T9, 0, T3)
          emitter.label("csvsn_fi_cnt")
          emitter.addiu(S4, S4, 1)
          emitter.j("csvsn_fi_out")
          emitter.nop

          emitter.label("csvsn_f_dot")
          emitter.blez(S7, "csvsn_loop")
          emitter.nop
          emitter.ori(T9, ZERO, 46) # '.'
          emitter.slt(T8, S4, S1)
          emitter.beqz(T8, "csvsn_fd_cnt")
          emitter.nop
          emitter.beqz(S0, "csvsn_fd_cnt")
          emitter.nop
          emitter.addu(T3, S0, S4)
          emitter.sb(T9, 0, T3)
          emitter.label("csvsn_fd_cnt")
          emitter.addiu(S4, S4, 1)
          emitter.lw(T4, 20, SP)
          emitter.addiu(T1, SP, 0)
          emitter.move(T2, ZERO)
          emitter.ori(T8, ZERO, 10)
          emitter.label("csvsn_ff_loop")
          emitter.divu(T4, T8)
          emitter.mfhi(T9)
          emitter.mflo(T4)
          emitter.addiu(T9, T9, 48)
          emitter.addu(T3, T1, T2)
          emitter.sb(T9, 0, T3)
          emitter.addiu(T2, T2, 1)
          emitter.slt(T3, T2, S7)
          emitter.bnez(T3, "csvsn_ff_loop")
          emitter.nop
          emitter.label("csvsn_ff_out")
          emitter.addiu(T2, T2, -1)
          emitter.bltz(T2, "csvsn_loop")
          emitter.nop
          emitter.addu(T3, T1, T2)
          emitter.lbu(T9, 0, T3)
          emitter.slt(T8, S4, S1)
          emitter.beqz(T8, "csvsn_ff_cnt")
          emitter.nop
          emitter.beqz(S0, "csvsn_ff_cnt")
          emitter.nop
          emitter.addu(T3, S0, S4)
          emitter.sb(T9, 0, T3)
          emitter.label("csvsn_ff_cnt")
          emitter.addiu(S4, S4, 1)
          emitter.j("csvsn_ff_out")
          emitter.nop

          # Integer specifiers: %d, %i, %u, %x, %X, %p
          emitter.label("csvsn_int")
          emitter.lw(T2, 24, SP)
          emitter.slti(T2, T2, 2) # < 'll'?
          emitter.bnez(T2, "csvsn_ld32")
          emitter.nop
          emitter.addiu(S3, S3, 7)
          emitter.addiu(T2, ZERO, -8)
          emitter.and_(S3, S3, T2)
          emitter.lw(T4, 0, S3)
          emitter.addiu(S3, S3, 8)
          emitter.j("csvsn_int_fmt")
          emitter.nop
          emitter.label("csvsn_ld32")
          emitter.lw(T4, 0, S3)
          emitter.addiu(S3, S3, 4)

          emitter.label("csvsn_int_fmt")
          emitter.ori(T8, ZERO, 10) # base = 10
          emitter.move(T7, ZERO)    # hex_upper = 0
          emitter.move(T6, ZERO)    # neg_sign = 0

          emitter.ori(T1, ZERO, 112) # 'p'
          emitter.bne(T0, T1, "csvsn_chk_x")
          emitter.nop
          emitter.ori(T8, ZERO, 16)
          emitter.ori(T9, ZERO, 48) # '0'
          emitter.slt(T2, S4, S1); emitter.beqz(T2, "csvsn_p1"); emitter.nop; emitter.beqz(S0, "csvsn_p1"); emitter.nop; emitter.addu(T3, S0, S4); emitter.sb(T9, 0, T3)
          emitter.label("csvsn_p1"); emitter.addiu(S4, S4, 1)
          emitter.ori(T9, ZERO, 120) # 'x'
          emitter.slt(T2, S4, S1); emitter.beqz(T2, "csvsn_p2"); emitter.nop; emitter.beqz(S0, "csvsn_p2"); emitter.nop; emitter.addu(T3, S0, S4); emitter.sb(T9, 0, T3)
          emitter.label("csvsn_p2"); emitter.addiu(S4, S4, 1)
          emitter.j("csvsn_digits")
          emitter.nop

          emitter.label("csvsn_chk_x")
          emitter.ori(T1, ZERO, 120) # 'x'
          emitter.bne(T0, T1, "csvsn_chk_X")
          emitter.nop
          emitter.ori(T8, ZERO, 16)
          emitter.j("csvsn_digits")
          emitter.nop
          emitter.label("csvsn_chk_X")
          emitter.ori(T1, ZERO, 88) # 'X'
          emitter.bne(T0, T1, "csvsn_chk_u")
          emitter.nop
          emitter.ori(T8, ZERO, 16)
          emitter.ori(T7, ZERO, 1)
          emitter.j("csvsn_digits")
          emitter.nop
          emitter.label("csvsn_chk_u")
          emitter.ori(T1, ZERO, 117) # 'u'
          emitter.beq(T0, T1, "csvsn_digits")
          emitter.nop
          # Signed %d / %i
          emitter.bgez(T4, "csvsn_digits")
          emitter.nop
          emitter.subu(T4, ZERO, T4)
          emitter.ori(T6, ZERO, 1)

          emitter.label("csvsn_digits")
          emitter.addiu(T1, SP, 0) # 16B reversed digit scratch
          emitter.move(T2, ZERO)
          emitter.label("csvsn_dloop")
          emitter.divu(T4, T8)
          emitter.mfhi(T9)
          emitter.mflo(T4)
          emitter.sltiu(T3, T9, 10)
          emitter.bnez(T3, "csvsn_d09")
          emitter.nop
          emitter.beqz(T7, "csvsn_daf")
          emitter.nop
          emitter.addiu(T9, T9, 55) # 'A' - 10
          emitter.j("csvsn_dst")
          emitter.nop
          emitter.label("csvsn_daf")
          emitter.addiu(T9, T9, 87) # 'a' - 10
          emitter.j("csvsn_dst")
          emitter.nop
          emitter.label("csvsn_d09")
          emitter.addiu(T9, T9, 48)
          emitter.label("csvsn_dst")
          emitter.addu(T3, T1, T2)
          emitter.sb(T9, 0, T3)
          emitter.addiu(T2, T2, 1)
          emitter.bnez(T4, "csvsn_dloop")
          emitter.nop

          # Pad & sign
          emitter.addu(T5, T2, T6) # total_len = digits + neg_sign
          emitter.ori(T3, ZERO, 48)
          emitter.bne(S5, T3, "csvsn_sp_pad")
          emitter.nop
          # Zero-pad: emit '-' sign BEFORE '0' padding
          emitter.beqz(T6, "csvsn_sp_pad")
          emitter.nop
          emitter.ori(T9, ZERO, 45)
          emitter.slt(T3, S4, S1); emitter.beqz(T3, "csvsn_zs"); emitter.nop; emitter.beqz(S0, "csvsn_zs"); emitter.nop; emitter.addu(T3, S0, S4); emitter.sb(T9, 0, T3)
          emitter.label("csvsn_zs"); emitter.addiu(S4, S4, 1)
          emitter.move(T6, ZERO)

          emitter.label("csvsn_sp_pad")
          emitter.slt(T3, T5, S6)
          emitter.beqz(T3, "csvsn_late_sign")
          emitter.nop
          emitter.slt(T3, S4, S1); emitter.beqz(T3, "csvsn_pc"); emitter.nop; emitter.beqz(S0, "csvsn_pc"); emitter.nop; emitter.addu(T3, S0, S4); emitter.sb(S5, 0, T3)
          emitter.label("csvsn_pc")
          emitter.addiu(S4, S4, 1)
          emitter.addiu(T5, T5, 1)
          emitter.j("csvsn_sp_pad")
          emitter.nop

          emitter.label("csvsn_late_sign")
          emitter.beqz(T6, "csvsn_dout")
          emitter.nop
          emitter.ori(T9, ZERO, 45)
          emitter.slt(T3, S4, S1); emitter.beqz(T3, "csvsn_ls"); emitter.nop; emitter.beqz(S0, "csvsn_ls"); emitter.nop; emitter.addu(T3, S0, S4); emitter.sb(T9, 0, T3)
          emitter.label("csvsn_ls"); emitter.addiu(S4, S4, 1)

          emitter.label("csvsn_dout")
          emitter.addiu(T2, T2, -1)
          emitter.bltz(T2, "csvsn_loop")
          emitter.nop
          emitter.addu(T3, T1, T2)
          emitter.lbu(T9, 0, T3)
          emitter.slt(T3, S4, S1); emitter.beqz(T3, "csvsn_dc"); emitter.nop; emitter.beqz(S0, "csvsn_dc"); emitter.nop; emitter.addu(T3, S0, S4); emitter.sb(T9, 0, T3)
          emitter.label("csvsn_dc")
          emitter.addiu(S4, S4, 1)
          emitter.j("csvsn_dout")
          emitter.nop

          emitter.label("csvsn_finish")
          emitter.bltz(S1, "csvsn_ret")
          emitter.nop
          emitter.beqz(S0, "csvsn_ret")
          emitter.nop
          emitter.move(T0, S4)
          emitter.slt(T1, S1, T0)
          emitter.beqz(T1, "csvsn_nul")
          emitter.nop
          emitter.move(T0, S1)
          emitter.label("csvsn_nul")
          emitter.addu(T2, S0, T0)
          emitter.sb(ZERO, 0, T2)
          emitter.label("csvsn_ret")
          emitter.move(V0, S4)
          emitter.lw(S7, 28, SP)
          emitter.lw(S6, 32, SP)
          emitter.lw(S5, 36, SP)
          emitter.lw(S4, 40, SP)
          emitter.lw(S3, 44, SP)
          emitter.lw(S2, 48, SP)
          emitter.lw(S1, 52, SP)
          emitter.lw(S0, 56, SP)
          emitter.lw(RA, 60, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 64)

          # =====================================================================
          # Single-Precision libm (`$f12`, `$f14` -> `$f0`)
          # =====================================================================
        when "cshim_sinf"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.mfc1(A0, F12)
          emitter.call("Citrine_MathSin")
          emitter.mtc1(V0, F0)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_cosf"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.mfc1(A0, F12)
          emitter.call("Citrine_MathCos")
          emitter.mtc1(V0, F0)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_tanf"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.mfc1(A0, F12)
          emitter.call("Citrine_MathTan")
          emitter.mtc1(V0, F0)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_atan2f"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.mfc1(A0, F12)
          emitter.mfc1(A1, F14)
          emitter.call("Citrine_MathAtan2")
          emitter.mtc1(V0, F0)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_atanf"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.mfc1(A0, F12)
          emitter.lui(A1, 0x3F80) # 1.0f
          emitter.call("Citrine_MathAtan2")
          emitter.mtc1(V0, F0)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_asinf"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.lui(T0, 0x3F80) # 1.0f
          emitter.mtc1(T0, F1)
          emitter.mul_s(F2, F12, F12)
          emitter.sub_s(F2, F1, F2)
          emitter.mtc1(ZERO, F3)
          emitter.c_lt_s(F2, F3)
          emitter.bc1f("csasin_ok")
          emitter.nop
          emitter.mov_s(F2, F3)
          emitter.label("csasin_ok")
          emitter.sqrt_s(F2, F2)
          emitter.mfc1(A0, F12)
          emitter.mfc1(A1, F2)
          emitter.call("Citrine_MathAtan2")
          emitter.mtc1(V0, F0)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_acosf"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.lui(T0, 0x3F80)
          emitter.mtc1(T0, F1)
          emitter.mul_s(F2, F12, F12)
          emitter.sub_s(F2, F1, F2)
          emitter.mtc1(ZERO, F3)
          emitter.c_lt_s(F2, F3)
          emitter.bc1f("csacos_ok")
          emitter.nop
          emitter.mov_s(F2, F3)
          emitter.label("csacos_ok")
          emitter.sqrt_s(F2, F2)
          emitter.mfc1(A0, F2)
          emitter.mfc1(A1, F12)
          emitter.call("Citrine_MathAtan2")
          emitter.mtc1(V0, F0)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_sqrtf"
          emitter.abs_s(F1, F12)
          emitter.sqrt_s(F0, F1)
          emitter.jr(RA)
          emitter.nop
        when "cshim_fabsf"
          emitter.abs_s(F0, F12)
          emitter.jr(RA)
          emitter.nop
        when "cshim_copysignf"
          emitter.mfc1(T0, F12)
          emitter.mfc1(T1, F14)
          emitter.lui(T2, 0x7FFF)
          emitter.ori(T2, T2, 0xFFFF)
          emitter.and_(T0, T0, T2)
          emitter.lui(T2, 0x8000)
          emitter.and_(T1, T1, T2)
          emitter.or_(T0, T0, T1)
          emitter.mtc1(T0, F0)
          emitter.jr(RA)
          emitter.nop
        when "cshim_truncf"
          emitter.abs_s(F1, F12)
          emitter.lui(T0, 0x4B00) # 8388608.0f
          emitter.mtc1(T0, F2)
          emitter.c_lt_s(F1, F2)
          emitter.bc1t("cstrunc_cvt")
          emitter.nop
          emitter.mov_s(F0, F12)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cstrunc_cvt")
          emitter.cvt_w_s(F1, F12)
          emitter.cvt_s_w(F0, F1)
          emitter.jr(RA)
          emitter.nop
        when "cshim_floorf"
          emitter.abs_s(F1, F12)
          emitter.lui(T0, 0x4B00)
          emitter.mtc1(T0, F2)
          emitter.c_lt_s(F1, F2)
          emitter.bc1t("csflr_cvt")
          emitter.nop
          emitter.mov_s(F0, F12)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csflr_cvt")
          emitter.cvt_w_s(F1, F12)
          emitter.cvt_s_w(F0, F1)
          emitter.c_lt_s(F12, F0) # x < trunc(x)?
          emitter.bc1f("csflr_ok")
          emitter.nop
          emitter.lui(T0, 0x3F80)
          emitter.mtc1(T0, F2)
          emitter.sub_s(F0, F0, F2)
          emitter.label("csflr_ok")
          emitter.jr(RA)
          emitter.nop
        when "cshim_ceilf"
          emitter.abs_s(F1, F12)
          emitter.lui(T0, 0x4B00)
          emitter.mtc1(T0, F2)
          emitter.c_lt_s(F1, F2)
          emitter.bc1t("csceil_cvt")
          emitter.nop
          emitter.mov_s(F0, F12)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csceil_cvt")
          emitter.cvt_w_s(F1, F12)
          emitter.cvt_s_w(F0, F1)
          emitter.c_lt_s(F0, F12) # trunc(x) < x?
          emitter.bc1f("csceil_ok")
          emitter.nop
          emitter.lui(T0, 0x3F80)
          emitter.mtc1(T0, F2)
          emitter.add_s(F0, F0, F2)
          emitter.label("csceil_ok")
          emitter.jr(RA)
          emitter.nop
        when "cshim_roundf"
          emitter.abs_s(F1, F12)
          emitter.lui(T0, 0x4B00)
          emitter.mtc1(T0, F2)
          emitter.c_lt_s(F1, F2)
          emitter.bc1t("csrnd_cvt")
          emitter.nop
          emitter.mov_s(F0, F12)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csrnd_cvt")
          emitter.lui(T0, 0x3F00) # 0.5f
          emitter.mfc1(T1, F12)
          emitter.lui(T2, 0x8000)
          emitter.and_(T1, T1, T2)
          emitter.or_(T0, T0, T1) # ±0.5f matching sign of x
          emitter.mtc1(T0, F2)
          emitter.add_s(F1, F12, F2)
          emitter.cvt_w_s(F1, F1)
          emitter.cvt_s_w(F0, F1)
          emitter.jr(RA)
          emitter.nop
        when "cshim_fmodf"
          emitter.div_s_fpu(F1, F12, F14)
          emitter.abs_s(F2, F1)
          emitter.lui(T0, 0x4B00)
          emitter.mtc1(T0, F3)
          emitter.c_lt_s(F2, F3)
          emitter.bc1f("csfmod_zero")
          emitter.nop
          emitter.cvt_w_s(F1, F1)
          emitter.cvt_s_w(F1, F1)
          emitter.mul_s(F1, F1, F14)
          emitter.sub_s(F0, F12, F1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csfmod_zero")
          emitter.mtc1(ZERO, F0)
          emitter.jr(RA)
          emitter.nop
        when "cshim_remainderf" # IEEE-754 round-half-to-even remainder: x - round_even(x / y) * y
          emitter.div_s_fpu(F1, F12, F14)
          emitter.abs_s(F2, F1)
          emitter.lui(T0, 0x4B00) # 8388608.0f
          emitter.mtc1(T0, F3)
          emitter.c_lt_s(F2, F3)
          emitter.bc1f("csrem_zero")
          emitter.nop
          emitter.cvt_w_s(F2, F1)
          emitter.mfc1(T1, F2)      # truncated integer quotient q_i
          emitter.cvt_s_w(F2, F2)   # t = float(q_i)
          emitter.sub_s(F3, F1, F2) # r = q - t in (-1, 1)
          emitter.lui(T0, 0x3F00)   # 0.5f
          emitter.mtc1(T0, F4)
          emitter.lui(T0, 0x3F80) # 1.0f
          emitter.mtc1(T0, F5)
          # Check r > 0.5f or (r == 0.5f && (q_i & 1) != 0)
          emitter.c_lt_s(F4, F3)
          emitter.bc1t("csrem_inc")
          emitter.nop
          emitter.c_eq_s(F3, F4)
          emitter.bc1f("csrem_chk_neg")
          emitter.nop
          emitter.andi(T2, T1, 1)
          emitter.bnez(T2, "csrem_inc")
          emitter.nop
          emitter.j("csrem_apply")
          emitter.nop
          emitter.label("csrem_inc")
          emitter.add_s(F2, F2, F5)
          emitter.j("csrem_apply")
          emitter.nop

          emitter.label("csrem_chk_neg")
          emitter.neg_s(F4, F4) # -0.5f
          emitter.c_lt_s(F3, F4)
          emitter.bc1t("csrem_dec")
          emitter.nop
          emitter.c_eq_s(F3, F4)
          emitter.bc1f("csrem_apply")
          emitter.nop
          emitter.andi(T2, T1, 1)
          emitter.beqz(T2, "csrem_apply")
          emitter.nop
          emitter.label("csrem_dec")
          emitter.sub_s(F2, F2, F5)

          emitter.label("csrem_apply")
          emitter.mul_s(F2, F2, F14)
          emitter.sub_s(F0, F12, F2)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csrem_zero")
          emitter.mtc1(ZERO, F0)
          emitter.jr(RA)
          emitter.nop
        when "cshim_hypotf"
          emitter.mul_s(F1, F12, F12)
          emitter.mul_s(F2, F14, F14)
          emitter.add_s(F1, F1, F2)
          emitter.sqrt_s(F0, F1)
          emitter.jr(RA)
          emitter.nop
        when "cshim_cbrtf"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.li(T0, 0x3EAAAAAB_u32) # 1.0f / 3.0f
          emitter.mtc1(T0, F14)
          emitter.call("cshim_powf")
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_fmaf" # F12 = x, F14 = y, A2 = z_bits (MIPS O32 3rd float arg passes in GPR $a2!)
          emitter.mtc1(A2, F1)
          emitter.mul_s(F0, F12, F14)
          emitter.add_s(F0, F0, F1)
          emitter.jr(RA)
          emitter.nop
        when "cshim_fminf"
          emitter.mov_s(F0, F12)
          emitter.c_lt_s(F14, F12)
          emitter.bc1f("csfmin_ok")
          emitter.nop
          emitter.mov_s(F0, F14)
          emitter.label("csfmin_ok")
          emitter.jr(RA)
          emitter.nop
        when "cshim_fmaxf"
          emitter.mov_s(F0, F12)
          emitter.c_lt_s(F12, F14)
          emitter.bc1f("csfmax_ok")
          emitter.nop
          emitter.mov_s(F0, F14)
          emitter.label("csfmax_ok")
          emitter.jr(RA)
          emitter.nop
        when "cshim_ldexpf" # F12 = x, A1 = exp -> F0 = x * 2^exp
          emitter.mfc1(T0, F12)
          emitter.srl(T1, T0, 23)
          emitter.andi(T1, T1, 0xFF)
          emitter.beqz(T1, "csldx_same")
          emitter.nop
          emitter.ori(T2, ZERO, 0xFF)
          emitter.beq(T1, T2, "csldx_same")
          emitter.nop
          emitter.addu(T1, T1, A1)
          emitter.blez(T1, "csldx_zero")
          emitter.nop
          emitter.slti(T2, T1, 255)
          emitter.beqz(T2, "csldx_inf")
          emitter.nop
          emitter.li(T3, 0x807FFFFF_u32)
          emitter.and_(T0, T0, T3)
          emitter.sll(T1, T1, 23)
          emitter.or_(T0, T0, T1)
          emitter.mtc1(T0, F0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csldx_zero")
          emitter.lui(T3, 0x8000)
          emitter.and_(T0, T0, T3)
          emitter.mtc1(T0, F0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csldx_inf")
          emitter.lui(T3, 0x8000)
          emitter.and_(T0, T0, T3)
          emitter.lui(T2, 0x7F80)
          emitter.or_(T0, T0, T2)
          emitter.mtc1(T0, F0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csldx_same")
          emitter.mov_s(F0, F12)
          emitter.jr(RA)
          emitter.nop
        when "cshim_frexpf" # F12 = x, A1 = int *exp -> F0 in [0.5, 1.0)
          emitter.mfc1(T0, F12)
          emitter.srl(T1, T0, 23)
          emitter.andi(T1, T1, 0xFF)
          emitter.bnez(T1, "csfrx_nz")
          emitter.nop
          emitter.beqz(A1, "csfrx_zret")
          emitter.nop
          emitter.sw(ZERO, 0, A1)
          emitter.label("csfrx_zret")
          emitter.mov_s(F0, F12)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csfrx_nz")
          emitter.addiu(T1, T1, -126)
          emitter.beqz(A1, "csfrx_setm")
          emitter.nop
          emitter.sw(T1, 0, A1)
          emitter.label("csfrx_setm")
          emitter.li(T2, 0x807FFFFF_u32)
          emitter.and_(T0, T0, T2)
          emitter.lui(T3, 0x3F00) # exp = 126 -> [0.5, 1.0)
          emitter.or_(T0, T0, T3)
          emitter.mtc1(T0, F0)
          emitter.jr(RA)
          emitter.nop
        when "cshim_log2f"
          # IEEE-754 mantissa decomposition x = 2^e * m (m in [1, 2)), Padé log2(1+u) = u*(2.88539008 + 0.96179669*u)/(2 + u)
          emitter.mfc1(T0, F12)
          emitter.blez(T0, "cslog2_neg")
          emitter.nop
          emitter.srl(T1, T0, 23)
          emitter.andi(T1, T1, 0xFF)
          emitter.addiu(T1, T1, -127) # e
          emitter.mtc1(T1, F1)
          emitter.cvt_s_w(F1, F1) # float(e)
          emitter.li(T2, 0x007FFFFF_u32)
          emitter.and_(T0, T0, T2)
          emitter.lui(T3, 0x3F80)
          emitter.or_(T0, T0, T3)
          emitter.mtc1(T0, F2)           # m in [1.0, 2.0)
          emitter.mtc1(T3, F3)           # 1.0f
          emitter.sub_s(F2, F2, F3)      # u = m - 1 in [0.0, 1.0)
          emitter.li(T2, 0x3F76384E_u32) # 0.96179669f
          emitter.mtc1(T2, F4)
          emitter.mul_s(F4, F4, F2)
          emitter.li(T2, 0x4038AA3B_u32) # 2.88539008f
          emitter.mtc1(T2, F5)
          emitter.add_s(F4, F4, F5)
          emitter.mul_s(F4, F4, F2)
          emitter.lui(T2, 0x4000) # 2.0f
          emitter.mtc1(T2, F5)
          emitter.add_s(F5, F5, F2)
          emitter.div_s_fpu(F4, F4, F5)
          emitter.add_s(F0, F1, F4)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cslog2_neg")
          emitter.lui(T0, 0xFF80) # -Inf
          emitter.mtc1(T0, F0)
          emitter.jr(RA)
          emitter.nop
        when "cshim_logf"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.call("cshim_log2f")
          emitter.li(T0, 0x3F317218_u32) # ln(2) = 0.69314718f
          emitter.mtc1(T0, F1)
          emitter.mul_s(F0, F0, F1)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_log10f"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.call("cshim_log2f")
          emitter.li(T0, 0x3E9A209B_u32) # log10(2) = 0.301029995f
          emitter.mtc1(T0, F1)
          emitter.mul_s(F0, F0, F1)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_exp2f"
          # Clamp x to [-126, 127], split x = k + f (f in [0, 1)), 4th-degree minimax 2^f * 2^k
          emitter.li(T0, 0x42FE0000_u32) # 127.0f
          emitter.mtc1(T0, F1)
          emitter.c_lt_s(F1, F12)
          emitter.bc1t("csexp2_inf")
          emitter.nop
          emitter.li(T0, 0xC2FC0000_u32) # -126.0f
          emitter.mtc1(T0, F1)
          emitter.c_lt_s(F12, F1)
          emitter.bc1t("csexp2_zero")
          emitter.nop
          emitter.cvt_w_s(F1, F12)
          emitter.mfc1(T1, F1) # k
          emitter.cvt_s_w(F2, F1)
          emitter.c_lt_s(F12, F2)
          emitter.bc1f("csexp2_k_ok")
          emitter.nop
          emitter.addiu(T1, T1, -1)
          emitter.lui(T0, 0x3F80)
          emitter.mtc1(T0, F3)
          emitter.sub_s(F2, F2, F3)
          emitter.label("csexp2_k_ok")
          emitter.sub_s(F3, F12, F2) # f in [0, 1)
          # p(f) = 1.0 + f*(0.693153 + f*(0.240153 + f*(0.0558282 + f*0.00898898)))
          emitter.li(T0, 0x3C134300_u32) # 0.00898898f
          emitter.mtc1(T0, F4)
          emitter.mul_s(F4, F4, F3)
          emitter.li(T0, 0x3D64AA9C_u32) # 0.0558282f
          emitter.mtc1(T0, F5)
          emitter.add_s(F4, F4, F5)
          emitter.mul_s(F4, F4, F3)
          emitter.li(T0, 0x3E75E9F8_u32) # 0.240153f
          emitter.mtc1(T0, F5)
          emitter.add_s(F4, F4, F5)
          emitter.mul_s(F4, F4, F3)
          emitter.li(T0, 0x3F31727C_u32) # 0.693153f
          emitter.mtc1(T0, F5)
          emitter.add_s(F4, F4, F5)
          emitter.mul_s(F4, F4, F3)
          emitter.lui(T0, 0x3F80)
          emitter.mtc1(T0, F5)
          emitter.add_s(F4, F4, F5)
          emitter.addiu(T1, T1, 127)
          emitter.sll(T1, T1, 23)
          emitter.mtc1(T1, F5) # 2^k
          emitter.mul_s(F0, F4, F5)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csexp2_inf")
          emitter.lui(T0, 0x7F80)
          emitter.mtc1(T0, F0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csexp2_zero")
          emitter.mtc1(ZERO, F0)
          emitter.jr(RA)
          emitter.nop
        when "cshim_expf"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.li(T0, 0x3FB8AA3B_u32) # log2(e) = 1.44269504f
          emitter.mtc1(T0, F1)
          emitter.mul_s(F12, F12, F1)
          emitter.call("cshim_exp2f")
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_powf"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          # y == 0.0f -> 1.0f
          emitter.mtc1(ZERO, F1)
          emitter.c_eq_s(F14, F1)
          emitter.bc1f("cspow_ynz")
          emitter.nop
          emitter.lui(T0, 0x3F80)
          emitter.mtc1(T0, F0)
          emitter.j("cspow_ret")
          emitter.nop
          emitter.label("cspow_ynz")
          # x == 0.0f -> 0.0f
          emitter.c_eq_s(F12, F1)
          emitter.bc1f("cspow_xnz")
          emitter.nop
          emitter.mtc1(ZERO, F0)
          emitter.j("cspow_ret")
          emitter.nop
          emitter.label("cspow_xnz")
          emitter.mfc1(S0, F14) # save y bits
          emitter.move(S1, ZERO)
          emitter.c_lt_s(F12, F1)
          emitter.bc1f("cspow_pos")
          emitter.nop
          emitter.cvt_w_s(F2, F14)
          emitter.mfc1(T1, F2)
          emitter.andi(S1, T1, 1) # odd integer exponent sign flip
          emitter.abs_s(F12, F12)
          emitter.label("cspow_pos")
          emitter.call("cshim_log2f")
          emitter.mtc1(S0, F1)
          emitter.mul_s(F12, F0, F1)
          emitter.call("cshim_exp2f")
          emitter.beqz(S1, "cspow_ret")
          emitter.nop
          emitter.neg_s(F0, F0)
          emitter.label("cspow_ret")
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)

          # =====================================================================
          # LLVM compiler-rt IEEE-754 binary64 (`double`) Soft-Float Shims
          # =====================================================================
        when "cshim___extendsfdf2" # F12 (float32) -> {V0 (lo32), V1 (hi32)}
          emitter.mfc1(T0, F12)
          emitter.lui(T1, 0x8000)
          emitter.and_(T1, T0, T1) # sign
          emitter.srl(T2, T0, 23)
          emitter.andi(T2, T2, 0xFF) # e8
          emitter.li(T3, 0x007FFFFF_u32)
          emitter.and_(T3, T0, T3) # m23
          emitter.bnez(T2, "csext_chk_inf")
          emitter.nop
          # e8 == 0: ±0.0 or subnormal
          emitter.bnez(T3, "csext_sub")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.move(V1, T1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csext_sub")
          emitter.ori(T2, ZERO, 897)
          emitter.lui(T4, 0x0080)
          emitter.label("csext_sub_lp")
          emitter.sll(T3, T3, 1)
          emitter.addiu(T2, T2, -1)
          emitter.and_(T5, T3, T4)
          emitter.beqz(T5, "csext_sub_lp")
          emitter.nop
          emitter.li(T4, 0x007FFFFF_u32)
          emitter.and_(T3, T3, T4)
          emitter.j("csext_pack")
          emitter.nop

          emitter.label("csext_chk_inf")
          emitter.ori(T4, ZERO, 0xFF)
          emitter.bne(T2, T4, "csext_norm")
          emitter.nop
          emitter.lui(T2, 0x7FF0)
          emitter.or_(V1, T1, T2)
          emitter.srl(T4, T3, 3)
          emitter.or_(V1, V1, T4)
          emitter.beqz(T3, "csext_inf_lo")
          emitter.nop
          emitter.lui(T4, 0x0008)
          emitter.or_(V1, V1, T4)
          emitter.label("csext_inf_lo")
          emitter.sll(V0, T3, 29)
          emitter.jr(RA)
          emitter.nop

          emitter.label("csext_norm")
          emitter.addiu(T2, T2, 896) # 1023 - 127
          emitter.label("csext_pack")
          emitter.sll(T2, T2, 20)
          emitter.srl(T4, T3, 3)
          emitter.or_(V1, T1, T2)
          emitter.or_(V1, V1, T4)
          emitter.sll(V0, T3, 29)
          emitter.jr(RA)
          emitter.nop
        when "cshim___truncdfsf2" # {A0 (lo32), A1 (hi32)} -> F0 (float32)
          emitter.lui(T1, 0x8000)
          emitter.and_(T1, A1, T1) # sign
          emitter.srl(T2, A1, 20)
          emitter.andi(T2, T2, 0x7FF) # e11
          emitter.li(T3, 0x000FFFFF_u32)
          emitter.and_(T3, A1, T3) # m_hi20

          emitter.ori(T4, ZERO, 0x7FF)
          emitter.bne(T2, T4, "cstrn_finite")
          emitter.nop
          emitter.or_(T5, T3, A0)
          emitter.lui(T6, 0x7F80)
          emitter.beqz(T5, "cstrn_pack_sp")
          emitter.nop
          emitter.lui(T6, 0x7FC0) # qNaN
          emitter.label("cstrn_pack_sp")
          emitter.or_(T0, T1, T6)
          emitter.mtc1(T0, F0)
          emitter.jr(RA)
          emitter.nop

          emitter.label("cstrn_finite")
          emitter.addiu(T2, T2, -896)
          emitter.slti(T4, T2, 255)
          emitter.bnez(T4, "cstrn_no_ovf")
          emitter.nop
          emitter.lui(T6, 0x7F80)
          emitter.or_(T0, T1, T6)
          emitter.mtc1(T0, F0)
          emitter.jr(RA)
          emitter.nop

          emitter.label("cstrn_no_ovf")
          emitter.bgtz(T2, "cstrn_norm")
          emitter.nop
          emitter.slti(T4, T2, -23)
          emitter.bnez(T4, "cstrn_zero")
          emitter.nop
          emitter.sll(T5, T3, 3)
          emitter.srl(T6, A0, 29)
          emitter.or_(T5, T5, T6)
          emitter.lui(T6, 0x0080)
          emitter.or_(T5, T5, T6)
          emitter.ori(T6, ZERO, 1)
          emitter.subu(T6, T6, T2)
          emitter.srlv(T5, T5, T6)
          emitter.or_(T0, T1, T5)
          emitter.mtc1(T0, F0)
          emitter.jr(RA)
          emitter.nop

          emitter.label("cstrn_zero")
          emitter.mtc1(T1, F0)
          emitter.jr(RA)
          emitter.nop

          emitter.label("cstrn_norm")
          emitter.sll(T2, T2, 23)
          emitter.sll(T5, T3, 3)
          emitter.srl(T6, A0, 29)
          emitter.or_(T5, T5, T6)
          emitter.or_(T0, T1, T2)
          emitter.or_(T0, T0, T5)
          emitter.srl(T7, A0, 28)
          emitter.andi(T7, T7, 1)
          emitter.addu(T0, T0, T7) # round-to-nearest
          emitter.mtc1(T0, F0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___negdf2"
          emitter.move(V0, A0)
          emitter.lui(T0, 0x8000)
          emitter.xor_(V1, A1, T0)
          emitter.jr(RA)
          emitter.nop
        when "cshim_fabs"
          emitter.move(V0, A0)
          emitter.lui(T0, 0x7FFF)
          emitter.ori(T0, T0, 0xFFFF)
          emitter.and_(V1, A1, T0)
          emitter.jr(RA)
          emitter.nop
        when "cshim_copysign"
          emitter.move(V0, A0)
          emitter.lui(T0, 0x7FFF)
          emitter.ori(T0, T0, 0xFFFF)
          emitter.and_(T1, A1, T0)
          emitter.lui(T0, 0x8000)
          emitter.and_(T2, A3, T0)
          emitter.or_(V1, T1, T2)
          emitter.jr(RA)
          emitter.nop
        when "cshim___floatsidf" # A0 (signed int32) -> {V0, V1} exact 53-bit double
          emitter.bnez(A0, "csfsi_nz")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.move(V1, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csfsi_nz")
          emitter.lui(T1, 0x8000)
          emitter.and_(T1, A0, T1) # sign
          emitter.move(T0, A0)
          emitter.bgez(T0, "csfsi_abs")
          emitter.nop
          emitter.subu(T0, ZERO, T0)
          emitter.label("csfsi_abs")
          emitter.ori(T2, ZERO, 1054) # 1023 + 31
          emitter.lui(T4, 0x8000)
          emitter.label("csfsi_norm")
          emitter.and_(T5, T0, T4)
          emitter.bnez(T5, "csfsi_found")
          emitter.nop
          emitter.sll(T0, T0, 1)
          emitter.addiu(T2, T2, -1)
          emitter.j("csfsi_norm")
          emitter.nop
          emitter.label("csfsi_found")
          emitter.sll(T0, T0, 1) # drop implicit leading 1; top 31 fractional bits now in T0[31:1]
          emitter.sll(T2, T2, 20)
          emitter.srl(T3, T0, 12)
          emitter.or_(V1, T1, T2)
          emitter.or_(V1, V1, T3)
          emitter.sll(V0, T0, 20)
          emitter.jr(RA)
          emitter.nop
        when "cshim___floatunsidf" # A0 (uint32) -> {V0, V1} exact 53-bit double
          emitter.bnez(A0, "csfusi_nz")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.move(V1, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csfusi_nz")
          emitter.move(T0, A0)
          emitter.ori(T2, ZERO, 1054)
          emitter.lui(T4, 0x8000)
          emitter.label("csfusi_norm")
          emitter.and_(T5, T0, T4)
          emitter.bnez(T5, "csfusi_found")
          emitter.nop
          emitter.sll(T0, T0, 1)
          emitter.addiu(T2, T2, -1)
          emitter.j("csfusi_norm")
          emitter.nop
          emitter.label("csfusi_found")
          emitter.sll(T0, T0, 1)
          emitter.sll(T2, T2, 20)
          emitter.srl(T3, T0, 12)
          emitter.or_(V1, T2, T3)
          emitter.sll(V0, T0, 20)
          emitter.jr(RA)
          emitter.nop
        when "cshim___fixdfsi", "cshim___fixunsdfsi"
          # Exact 53-bit binary64 -> 32-bit integer truncation
          emitter.srl(T2, A1, 20)
          emitter.andi(T2, T2, 0x7FF)
          emitter.addiu(T2, T2, -1023) # unbiased exp
          emitter.bltz(T2, "csfx_zero_#{sname}")
          emitter.nop
          emitter.slti(T3, T2, 32)
          emitter.beqz(T3, "csfx_sat_#{sname}")
          emitter.nop
          emitter.li(T3, 0x000FFFFF_u32)
          emitter.and_(T3, A1, T3)
          emitter.lui(T4, 0x0010)
          emitter.or_(T3, T3, T4) # 21-bit top mantissa (bit 20 = implicit 1)
          emitter.sll(T3, T3, 11) # bit 31 = implicit 1
          emitter.srl(T4, A0, 21) # next 11 bits from lo32[31:21]
          emitter.or_(T3, T3, T4) # full 32-bit significand at Q31!
          emitter.ori(T5, ZERO, 31)
          emitter.subu(T5, T5, T2)
          emitter.srlv(V0, T3, T5)
          if sname == "cshim___fixdfsi"
            emitter.bgez(A1, "csfx_ret_#{sname}")
            emitter.nop
            emitter.subu(V0, ZERO, V0)
          end
          emitter.label("csfx_ret_#{sname}")
          emitter.jr(RA)
          emitter.nop
          emitter.label("csfx_zero_#{sname}")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csfx_sat_#{sname}")
          if sname == "cshim___fixdfsi"
            emitter.bltz(A1, "csfx_sneg_#{sname}")
            emitter.nop
            emitter.lui(V0, 0x7FFF)
            emitter.ori(V0, V0, 0xFFFF)
            emitter.jr(RA)
            emitter.nop
            emitter.label("csfx_sneg_#{sname}")
            emitter.lui(V0, 0x8000)
          else
            emitter.li(V0, 0xFFFFFFFF_u32)
          end
          emitter.jr(RA)
          emitter.nop
        when "cshim___adddf3"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)
          emitter.move(S0, A2)
          emitter.move(S1, A3)
          emitter.call("cshim___truncdfsf2")
          emitter.mfc1(S2, F0)
          emitter.move(A0, S0)
          emitter.move(A1, S1)
          emitter.call("cshim___truncdfsf2")
          emitter.mtc1(S2, F1)
          emitter.add_s(F12, F1, F0)
          emitter.call("cshim___extendsfdf2")
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim___subdf3"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)
          emitter.move(S0, A2)
          emitter.move(S1, A3)
          emitter.call("cshim___truncdfsf2")
          emitter.mfc1(S2, F0)
          emitter.move(A0, S0)
          emitter.move(A1, S1)
          emitter.call("cshim___truncdfsf2")
          emitter.mtc1(S2, F1)
          emitter.sub_s(F12, F1, F0)
          emitter.call("cshim___extendsfdf2")
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim___muldf3"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)
          emitter.move(S0, A2)
          emitter.move(S1, A3)
          emitter.call("cshim___truncdfsf2")
          emitter.mfc1(S2, F0)
          emitter.move(A0, S0)
          emitter.move(A1, S1)
          emitter.call("cshim___truncdfsf2")
          emitter.mtc1(S2, F1)
          emitter.mul_s(F12, F1, F0)
          emitter.call("cshim___extendsfdf2")
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim___divdf3"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)
          emitter.move(S0, A2)
          emitter.move(S1, A3)
          emitter.call("cshim___truncdfsf2")
          emitter.mfc1(S2, F0)
          emitter.move(A0, S0)
          emitter.move(A1, S1)
          emitter.call("cshim___truncdfsf2")
          emitter.mtc1(S2, F1)
          emitter.div_s_fpu(F12, F1, F0)
          emitter.call("cshim___extendsfdf2")
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim___unorddf2"
          # Returns 1 if either A or B is NaN ((hi & 0x7FFFFFFF) > 0x7FF00000 || (== 0x7FF00000 && lo != 0))
          emitter.lui(T4, 0x7FFF)
          emitter.ori(T4, T4, 0xFFFF)
          emitter.lui(T5, 0x7FF0)
          emitter.and_(T0, A1, T4)
          emitter.sltu(T6, T5, T0)
          emitter.bnez(T6, "csuno_yes")
          emitter.nop
          emitter.bne(T0, T5, "csuno_chk_b")
          emitter.nop
          emitter.bnez(A0, "csuno_yes")
          emitter.nop
          emitter.label("csuno_chk_b")
          emitter.and_(T1, A3, T4)
          emitter.sltu(T6, T5, T1)
          emitter.bnez(T6, "csuno_yes")
          emitter.nop
          emitter.bne(T1, T5, "csuno_no")
          emitter.nop
          emitter.bnez(A2, "csuno_yes")
          emitter.nop
          emitter.label("csuno_no")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csuno_yes")
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
        when "cshim___cmpdf2_core"
          # Exact 64-bit IEEE-754 ordered comparison: returns V0 = -1 (<), 0 (==), +1 (>), +2 (unordered NaN)
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.call("cshim___unorddf2")
          emitter.lw(RA, 28, SP)
          emitter.addiu(SP, SP, 32)
          emitter.beqz(V0, "cscdf_ord")
          emitter.nop
          emitter.ori(V0, ZERO, 2)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cscdf_ord")
          emitter.lui(T4, 0x7FFF)
          emitter.ori(T4, T4, 0xFFFF)
          emitter.and_(T0, A1, T4)
          emitter.or_(T0, T0, A0)
          emitter.and_(T1, A3, T4)
          emitter.or_(T1, T1, A2)
          emitter.or_(T2, T0, T1)
          emitter.bnez(T2, "cscdf_nz")
          emitter.nop
          emitter.move(V0, ZERO) # +0.0 == -0.0
          emitter.jr(RA)
          emitter.nop
          emitter.label("cscdf_nz")
          emitter.xor_(T2, A1, A3)
          emitter.bgez(T2, "cscdf_same_sgn")
          emitter.nop
          emitter.bltz(A1, "cscdf_lt")
          emitter.nop
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cscdf_same_sgn")
          emitter.bne(A1, A3, "cscdf_hi_diff")
          emitter.nop
          emitter.beq(A0, A2, "cscdf_eq")
          emitter.nop
          emitter.sltu(T3, A0, A2)
          emitter.j("cscdf_mag_res")
          emitter.nop
          emitter.label("cscdf_hi_diff")
          emitter.sltu(T3, A1, A3)
          emitter.label("cscdf_mag_res")
          # T3 = 1 iff |a| < |b|; flip if both negative!
          emitter.bgez(A1, "cscdf_pos_mag")
          emitter.nop
          emitter.xori(T3, T3, 1)
          emitter.label("cscdf_pos_mag")
          emitter.bnez(T3, "cscdf_lt")
          emitter.nop
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cscdf_lt")
          emitter.li(V0, -1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cscdf_eq")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim___eqdf2", "cshim___nedf2"
          # LLVM/GCC soft-float convention: returns 0 iff a == b, non-zero (1) otherwise (including NaN!)
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.call("cshim___cmpdf2_core")
          emitter.sltu(V0, ZERO, V0)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim___ltdf2", "cshim___ledf2"
          # Convention: < 0 for a < b, 0 for a == b, > 0 (+1) for a > b OR NaN!
          emitter.jump("cshim___cmpdf2_core")
          emitter.nop
        when "cshim___gtdf2", "cshim___gedf2"
          # Convention: > 0 for a > b, 0 for a == b, < 0 (-1) for a < b OR NaN!
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.call("cshim___cmpdf2_core")
          emitter.ori(T0, ZERO, 2)
          emitter.bne(V0, T0, "csgtdf_ok_#{sname}")
          emitter.nop
          emitter.li(V0, -1)
          emitter.label("csgtdf_ok_#{sname}")
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)

          # Double-precision libm wrappers
        when "cshim_sin"       then emit_df_unary_via_sf(emitter, "cshim_sinf")
        when "cshim_cos"       then emit_df_unary_via_sf(emitter, "cshim_cosf")
        when "cshim_tan"       then emit_df_unary_via_sf(emitter, "cshim_tanf")
        when "cshim_asin"      then emit_df_unary_via_sf(emitter, "cshim_asinf")
        when "cshim_acos"      then emit_df_unary_via_sf(emitter, "cshim_acosf")
        when "cshim_atan"      then emit_df_unary_via_sf(emitter, "cshim_atanf")
        when "cshim_sqrt"      then emit_df_unary_via_sf(emitter, "cshim_sqrtf")
        when "cshim_trunc"     then emit_df_unary_via_sf(emitter, "cshim_truncf")
        when "cshim_floor"     then emit_df_unary_via_sf(emitter, "cshim_floorf")
        when "cshim_ceil"      then emit_df_unary_via_sf(emitter, "cshim_ceilf")
        when "cshim_round"     then emit_df_unary_via_sf(emitter, "cshim_roundf")
        when "cshim_log2"      then emit_df_unary_via_sf(emitter, "cshim_log2f")
        when "cshim_log"       then emit_df_unary_via_sf(emitter, "cshim_logf")
        when "cshim_log10"     then emit_df_unary_via_sf(emitter, "cshim_log10f")
        when "cshim_exp2"      then emit_df_unary_via_sf(emitter, "cshim_exp2f")
        when "cshim_exp"       then emit_df_unary_via_sf(emitter, "cshim_expf")
        when "cshim_cbrt"      then emit_df_unary_via_sf(emitter, "cshim_cbrtf")
        when "cshim_atan2"     then emit_df_binary_via_sf(emitter, "cshim_atan2f")
        when "cshim_pow"       then emit_df_binary_via_sf(emitter, "cshim_powf")
        when "cshim_fmod"      then emit_df_binary_via_sf(emitter, "cshim_fmodf")
        when "cshim_remainder" then emit_df_binary_via_sf(emitter, "cshim_remainderf")
        when "cshim_hypot"     then emit_df_binary_via_sf(emitter, "cshim_hypotf")
        when "cshim_fmin"      then emit_df_binary_via_sf(emitter, "cshim_fminf")
        when "cshim_fmax"      then emit_df_binary_via_sf(emitter, "cshim_fmaxf")
        when "cshim_fma" # {A0,A1}=x, {A2,A3}=y, 16(SP)..23(SP)=z -> {V0,V1}
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)
          emitter.sw(S3, 12, SP)
          emitter.move(S0, A2)
          emitter.move(S1, A3)
          emitter.call("cshim___truncdfsf2")
          emitter.mfc1(S2, F0)
          emitter.move(A0, S0)
          emitter.move(A1, S1)
          emitter.call("cshim___truncdfsf2")
          emitter.mfc1(S3, F0)
          emitter.lw(A0, 48, SP)
          emitter.lw(A1, 52, SP)
          emitter.call("cshim___truncdfsf2")
          emitter.mtc1(S2, F1)
          emitter.mtc1(S3, F2)
          emitter.mul_s(F1, F1, F2)
          emitter.add_s(F12, F1, F0)
          emitter.call("cshim___extendsfdf2")
          emitter.lw(S3, 12, SP)
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim_ldexp" # {A0, A1} = double x, A2 = int exp -> {V0, V1}
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.move(S0, A2)
          emitter.call("cshim___truncdfsf2")
          emitter.mov_s(F12, F0)
          emitter.move(A1, S0)
          emitter.call("cshim_ldexpf")
          emitter.mov_s(F12, F0)
          emitter.call("cshim___extendsfdf2")
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)

          # =====================================================================
          # LLVM compiler-rt 64-bit Integer (`int64_t` / `uint64_t`) Shims
          # =====================================================================
        when "cshim___muldi3"
          # {A0(lo), A1(hi)} * {A2(lo), A3(hi)} -> {V0(lo), V1(hi)}
          emitter.multu(A0, A2)
          emitter.mflo(V0)
          emitter.mfhi(V1)
          emitter.mult(A0, A3)
          emitter.mflo(T0)
          emitter.addu(V1, V1, T0)
          emitter.mult(A1, A2)
          emitter.mflo(T1)
          emitter.addu(V1, V1, T1)
          emitter.jr(RA)
          emitter.nop
        when "cshim___udivmoddi4_core"
          # Divides {A1:A0} by {A3:A2} -> Quotient in {V1:V0}, Remainder in {T3:T2}
          emitter.or_(T0, A2, A3)
          emitter.bnez(T0, "csudm_nz")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.move(V1, ZERO)
          emitter.move(T2, ZERO)
          emitter.move(T3, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csudm_nz")
          # Fast path when upper 32 bits of both dividend and divisor are 0
          emitter.or_(T0, A1, A3)
          emitter.bnez(T0, "csudm_full64")
          emitter.nop
          emitter.divu(A0, A2)
          emitter.mflo(V0)
          emitter.move(V1, ZERO)
          emitter.mfhi(T2)
          emitter.move(T3, ZERO)
          emitter.jr(RA)
          emitter.nop

          emitter.label("csudm_full64")
          emitter.move(V0, A0)   # quo_lo
          emitter.move(V1, A1)   # quo_hi
          emitter.move(T2, ZERO) # rem_lo
          emitter.move(T3, ZERO) # rem_hi
          emitter.ori(T4, ZERO, 64)
          emitter.label("csudm_loop")
          emitter.srl(T5, T3, 31) # carry out of rem_hi
          emitter.sll(T3, T3, 1)
          emitter.srl(T6, T2, 31)
          emitter.or_(T3, T3, T6)
          emitter.sll(T2, T2, 1)
          emitter.srl(T6, V1, 31)
          emitter.or_(T2, T2, T6)
          emitter.sll(V1, V1, 1)
          emitter.srl(T6, V0, 31)
          emitter.or_(V1, V1, T6)
          emitter.sll(V0, V0, 1)

          emitter.bnez(T5, "csudm_sub")
          emitter.nop
          emitter.bne(T3, A3, "csudm_cmp_hi")
          emitter.nop
          emitter.sltu(T6, T2, A2)
          emitter.bnez(T6, "csudm_next")
          emitter.nop
          emitter.j("csudm_sub")
          emitter.nop
          emitter.label("csudm_cmp_hi")
          emitter.sltu(T6, T3, A3)
          emitter.bnez(T6, "csudm_next")
          emitter.nop

          emitter.label("csudm_sub")
          emitter.sltu(T6, T2, A2) # borrow
          emitter.subu(T2, T2, A2)
          emitter.subu(T3, T3, A3)
          emitter.subu(T3, T3, T6)
          emitter.ori(V0, V0, 1)

          emitter.label("csudm_next")
          emitter.addiu(T4, T4, -1)
          emitter.bgtz(T4, "csudm_loop")
          emitter.nop
          emitter.jr(RA)
          emitter.nop
        when "cshim___udivdi3"
          emitter.jump("cshim___udivmoddi4_core")
          emitter.nop
        when "cshim___umoddi3"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.call("cshim___udivmoddi4_core")
          emitter.move(V0, T2)
          emitter.move(V1, T3)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim___divdi3", "cshim___moddi3"
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          if sname == "cshim___divdi3"
            emitter.xor_(S0, A1, A3) # S0[31] = neg quotient
          else
            emitter.move(S0, A1) # S0[31] = neg remainder (sign of dividend)
          end
          emitter.bgez(A1, "csdiv64_a_ok_#{sname}")
          emitter.nop
          emitter.subu(A0, ZERO, A0)
          emitter.sltu(T0, ZERO, A0)
          emitter.subu(A1, ZERO, A1)
          emitter.subu(A1, A1, T0)
          emitter.label("csdiv64_a_ok_#{sname}")
          emitter.bgez(A3, "csdiv64_b_ok_#{sname}")
          emitter.nop
          emitter.subu(A2, ZERO, A2)
          emitter.sltu(T0, ZERO, A2)
          emitter.subu(A3, ZERO, A3)
          emitter.subu(A3, A3, T0)
          emitter.label("csdiv64_b_ok_#{sname}")
          emitter.call("cshim___udivmoddi4_core")
          if sname == "cshim___moddi3"
            emitter.move(V0, T2)
            emitter.move(V1, T3)
          end
          emitter.bgez(S0, "csdiv64_ret_#{sname}")
          emitter.nop
          emitter.subu(V0, ZERO, V0)
          emitter.sltu(T0, ZERO, V0)
          emitter.subu(V1, ZERO, V1)
          emitter.subu(V1, V1, T0)
          emitter.label("csdiv64_ret_#{sname}")
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "cshim___ashldi3" # {A0, A1} << A2
          emitter.andi(T0, A2, 63)
          emitter.bnez(T0, "csashl_nz")
          emitter.nop
          emitter.move(V0, A0)
          emitter.move(V1, A1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csashl_nz")
          emitter.sltiu(T1, T0, 32)
          emitter.beqz(T1, "csashl_ge32")
          emitter.nop
          emitter.sllv(V0, A0, T0)
          emitter.sllv(V1, A1, T0)
          emitter.ori(T2, ZERO, 32)
          emitter.subu(T2, T2, T0)
          emitter.srlv(T3, A0, T2)
          emitter.or_(V1, V1, T3)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csashl_ge32")
          emitter.addiu(T0, T0, -32)
          emitter.move(V0, ZERO)
          emitter.sllv(V1, A0, T0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___lshrdi3" # {A0, A1} >>u A2
          emitter.andi(T0, A2, 63)
          emitter.bnez(T0, "cslshr_nz")
          emitter.nop
          emitter.move(V0, A0)
          emitter.move(V1, A1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cslshr_nz")
          emitter.sltiu(T1, T0, 32)
          emitter.beqz(T1, "cslshr_ge32")
          emitter.nop
          emitter.srlv(V0, A0, T0)
          emitter.srlv(V1, A1, T0)
          emitter.ori(T2, ZERO, 32)
          emitter.subu(T2, T2, T0)
          emitter.sllv(T3, A1, T2)
          emitter.or_(V0, V0, T3)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cslshr_ge32")
          emitter.addiu(T0, T0, -32)
          emitter.srlv(V0, A1, T0)
          emitter.move(V1, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim___ashrdi3" # {A0, A1} >>s A2
          emitter.andi(T0, A2, 63)
          emitter.bnez(T0, "csashr_nz")
          emitter.nop
          emitter.move(V0, A0)
          emitter.move(V1, A1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csashr_nz")
          emitter.sltiu(T1, T0, 32)
          emitter.beqz(T1, "csashr_ge32")
          emitter.nop
          emitter.srlv(V0, A0, T0)
          emitter.srav(V1, A1, T0)
          emitter.ori(T2, ZERO, 32)
          emitter.subu(T2, T2, T0)
          emitter.sllv(T3, A1, T2)
          emitter.or_(V0, V0, T3)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csashr_ge32")
          emitter.addiu(T0, T0, -32)
          emitter.srav(V0, A1, T0)
          emitter.sra(V1, A1, 31)
          emitter.jr(RA)
          emitter.nop

          # =====================================================================
          # Single-Precision Soft-FP Fallback Shims (R5900 COP1 + IEEE NaN check)
          # =====================================================================
        when "cshim___addsf3"
          emitter.add_s(F0, F12, F14)
          emitter.jr(RA)
          emitter.nop
        when "cshim___subsf3"
          emitter.sub_s(F0, F12, F14)
          emitter.jr(RA)
          emitter.nop
        when "cshim___mulsf3"
          emitter.mul_s(F0, F12, F14)
          emitter.jr(RA)
          emitter.nop
        when "cshim___divsf3"
          emitter.div_s_fpu(F0, F12, F14)
          emitter.jr(RA)
          emitter.nop
        when "cshim___unordsf2"
          emitter.mfc1(T0, F12)
          emitter.mfc1(T1, F14)
          emitter.lui(T2, 0x7FFF)
          emitter.ori(T2, T2, 0xFFFF)
          emitter.lui(T3, 0x7F80)
          emitter.and_(T0, T0, T2)
          emitter.sltu(T4, T3, T0)
          emitter.bnez(T4, "csunosf_y")
          emitter.nop
          emitter.and_(T1, T1, T2)
          emitter.sltu(V0, T3, T1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("csunosf_y")
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
        when "cshim___eqsf2", "cshim___nesf2"
          emitter.ori(V0, ZERO, 1)
          emitter.c_eq_s(F12, F14)
          emitter.bc1f("cseqsf_ret_#{sname}")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.label("cseqsf_ret_#{sname}")
          emitter.jr(RA)
          emitter.nop
        when "cshim___ltsf2", "cshim___lesf2"
          emitter.li(V0, -1)
          emitter.c_lt_s(F12, F14)
          emitter.bc1t("csltsf_ret_#{sname}")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.c_eq_s(F12, F14)
          emitter.bc1t("csltsf_ret_#{sname}")
          emitter.nop
          emitter.ori(V0, ZERO, 1)
          emitter.label("csltsf_ret_#{sname}")
          emitter.jr(RA)
          emitter.nop
        when "cshim___gtsf2", "cshim___gesf2"
          emitter.ori(V0, ZERO, 1)
          emitter.c_lt_s(F14, F12)
          emitter.bc1t("csgtsf_ret_#{sname}")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.c_eq_s(F12, F14)
          emitter.bc1t("csgtsf_ret_#{sname}")
          emitter.nop
          emitter.li(V0, -1)
          emitter.label("csgtsf_ret_#{sname}")
          emitter.jr(RA)
          emitter.nop

          # =====================================================================
          # Single-Core PS2 R5900 `__atomic_*` & `__sync_*` Libcall Shims
          # =====================================================================
        when "cshim___sync_synchronize"
          emitter.emit(0x0000000F_u32) # R5900 `sync.l`
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_load_1"
          emitter.lbu(V0, 0, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_load_2"
          emitter.lhu(V0, 0, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_load_4"
          emitter.lw(V0, 0, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_load_8"
          emitter.lw(V0, 0, A0)
          emitter.lw(V1, 4, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_store_1"
          emitter.sb(A1, 0, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_store_2"
          emitter.sh(A1, 0, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_store_4"
          emitter.sw(A1, 0, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_store_8" # A0 = ptr, [A1 pad], {A2=lo, A3=hi}
          emitter.sw(A2, 0, A0)
          emitter.sw(A3, 4, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_exchange_1"
          emitter.lbu(V0, 0, A0)
          emitter.sb(A1, 0, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_exchange_2"
          emitter.lhu(V0, 0, A0)
          emitter.sh(A1, 0, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_exchange_4"
          emitter.lw(V0, 0, A0)
          emitter.sw(A1, 0, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_exchange_8" # A0 = ptr, [A1 pad], {A2=lo, A3=hi}
          emitter.lw(V0, 0, A0)
          emitter.lw(V1, 4, A0)
          emitter.sw(A2, 0, A0)
          emitter.sw(A3, 4, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_compare_exchange_1" # A0 = ptr, A1 = expected, A2 = desired
          emitter.lbu(T0, 0, A0)
          emitter.lbu(T1, 0, A1)
          emitter.bne(T0, T1, "cscas1_fail")
          emitter.nop
          emitter.sb(A2, 0, A0)
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cscas1_fail")
          emitter.sb(T0, 0, A1)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_compare_exchange_2"
          emitter.lhu(T0, 0, A0)
          emitter.lhu(T1, 0, A1)
          emitter.bne(T0, T1, "cscas2_fail")
          emitter.nop
          emitter.sh(A2, 0, A0)
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cscas2_fail")
          emitter.sh(T0, 0, A1)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_compare_exchange_4"
          emitter.lw(T0, 0, A0)
          emitter.lw(T1, 0, A1)
          emitter.bne(T0, T1, "cscas4_fail")
          emitter.nop
          emitter.sw(A2, 0, A0)
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cscas4_fail")
          emitter.sw(T0, 0, A1)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_compare_exchange_8" # A0 = ptr, A1 = expected, {A2=des_lo, A3=des_hi}
          emitter.lw(T0, 0, A0)
          emitter.lw(T1, 4, A0)
          emitter.lw(T2, 0, A1)
          emitter.lw(T3, 4, A1)
          emitter.bne(T0, T2, "cscas8_fail")
          emitter.nop
          emitter.bne(T1, T3, "cscas8_fail")
          emitter.nop
          emitter.sw(A2, 0, A0)
          emitter.sw(A3, 4, A0)
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("cscas8_fail")
          emitter.sw(T0, 0, A1)
          emitter.sw(T1, 4, A1)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_fetch_add_1", "cshim___atomic_fetch_sub_1",
             "cshim___atomic_fetch_or_1", "cshim___atomic_fetch_and_1", "cshim___atomic_fetch_xor_1"
          emitter.lbu(V0, 0, A0)
          case sname
          when "cshim___atomic_fetch_add_1" then emitter.addu(T0, V0, A1)
          when "cshim___atomic_fetch_sub_1" then emitter.subu(T0, V0, A1)
          when "cshim___atomic_fetch_or_1"  then emitter.or_(T0, V0, A1)
          when "cshim___atomic_fetch_and_1" then emitter.and_(T0, V0, A1)
          else                                   emitter.xor_(T0, V0, A1)
          end
          emitter.sb(T0, 0, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_fetch_add_2", "cshim___atomic_fetch_sub_2",
             "cshim___atomic_fetch_or_2", "cshim___atomic_fetch_and_2", "cshim___atomic_fetch_xor_2"
          emitter.lhu(V0, 0, A0)
          case sname
          when "cshim___atomic_fetch_add_2" then emitter.addu(T0, V0, A1)
          when "cshim___atomic_fetch_sub_2" then emitter.subu(T0, V0, A1)
          when "cshim___atomic_fetch_or_2"  then emitter.or_(T0, V0, A1)
          when "cshim___atomic_fetch_and_2" then emitter.and_(T0, V0, A1)
          else                                   emitter.xor_(T0, V0, A1)
          end
          emitter.sh(T0, 0, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_fetch_add_4", "cshim___atomic_fetch_sub_4",
             "cshim___atomic_fetch_or_4", "cshim___atomic_fetch_and_4", "cshim___atomic_fetch_xor_4"
          emitter.lw(V0, 0, A0)
          case sname
          when "cshim___atomic_fetch_add_4" then emitter.addu(T0, V0, A1)
          when "cshim___atomic_fetch_sub_4" then emitter.subu(T0, V0, A1)
          when "cshim___atomic_fetch_or_4"  then emitter.or_(T0, V0, A1)
          when "cshim___atomic_fetch_and_4" then emitter.and_(T0, V0, A1)
          else                                   emitter.xor_(T0, V0, A1)
          end
          emitter.sw(T0, 0, A0)
          emitter.jr(RA)
          emitter.nop
        when "cshim___atomic_fetch_add_8", "cshim___atomic_fetch_sub_8",
             "cshim___atomic_fetch_or_8", "cshim___atomic_fetch_and_8", "cshim___atomic_fetch_xor_8"
          # MIPS O32: A0 = ptr, [A1 8B-align pad], {A2=val_lo, A3=val_hi} -> old {V0, V1}
          emitter.lw(V0, 0, A0)
          emitter.lw(V1, 4, A0)
          case sname
          when "cshim___atomic_fetch_add_8"
            emitter.addu(T0, V0, A2)
            emitter.sltu(T2, T0, V0) # carry
            emitter.addu(T1, V1, A3)
            emitter.addu(T1, T1, T2)
          when "cshim___atomic_fetch_sub_8"
            emitter.sltu(T2, V0, A2) # borrow
            emitter.subu(T0, V0, A2)
            emitter.subu(T1, V1, A3)
            emitter.subu(T1, T1, T2)
          when "cshim___atomic_fetch_or_8"
            emitter.or_(T0, V0, A2)
            emitter.or_(T1, V1, A3)
          when "cshim___atomic_fetch_and_8"
            emitter.and_(T0, V0, A2)
            emitter.and_(T1, V1, A3)
          else
            emitter.xor_(T0, V0, A2)
            emitter.xor_(T1, V1, A3)
          end
          emitter.sw(T0, 0, A0)
          emitter.sw(T1, 4, A0)
          emitter.jr(RA)
          emitter.nop
        else
          return false
        end
        true
      end
    end
  end
end
