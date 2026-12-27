module Citrine
  module ISO
    class RuntimeSubroutines
      def self.emit_strings_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
        when "Citrine_StringAlloc" # A0 = num_bytes (including trailing NUL) -> V0 = GC-managed Atomic Heap String (0x8000F005)
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.addiu(S0, A0, -1)
          emitter.bgez(S0, "str_alloc_len_ok")
          emitter.nop
          emitter.move(S0, ZERO)
          emitter.label("str_alloc_len_ok")
          emitter.addiu(A0, S0, 1)
          emitter.call("Citrine_PointerMallocAtomic")
          emitter.lui(T0, 0x8000)
          emitter.ori(T0, T0, 0xF005) # FLAG_NO_SCAN | TypeKind::String
          emitter.sw(T0, -8, V0)
          emitter.sw(S0, -4, V0) # byte_len (matches .rodata -4(ptr) layout!)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_StrCmp" # A0 = s1, A1 = s2 -> V0 = (s1 == s2 ? 1 : 0)
          emitter.beq(A0, A1, "strcmp_eq")
          emitter.nop
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "strcmp_ne")
          emitter.nop
          emitter.sltu(T1, A1, T0)
          emitter.bnez(T1, "strcmp_ne")
          emitter.nop
          emitter.label("strcmp_loop")
          emitter.lbu(T2, 0, A0)
          emitter.lbu(T3, 0, A1)
          emitter.bne(T2, T3, "strcmp_ne")
          emitter.nop
          emitter.beqz(T2, "strcmp_eq")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A1, A1, 1)
          emitter.jump("strcmp_loop")
          emitter.nop
          emitter.label("strcmp_eq")
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("strcmp_ne")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_StringUpcase" # A0 = str_ptr -> V0 = new_str
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "upcase_has_str")
          emitter.nop
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("upcase_has_str")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(A0, 24, SP)
          emitter.move(T0, A0)
          emitter.move(T1, ZERO)
          emitter.label("upcase_len_loop")
          emitter.lbu(T2, 0, T0)
          emitter.beqz(T2, "upcase_len_done")
          emitter.nop
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T0, T0, 1)
          emitter.jump("upcase_len_loop")
          emitter.nop
          emitter.label("upcase_len_done")
          emitter.addiu(A0, T1, 1)
          emitter.call("Citrine_StringAlloc")
          emitter.lw(A0, 24, SP)
          emitter.move(T0, V0)
          emitter.label("upcase_copy_loop")
          emitter.lbu(T1, 0, A0)
          emitter.beqz(T1, "upcase_copy_done")
          emitter.nop
          emitter.ori(T2, ZERO, 97)
          emitter.sltu(T3, T1, T2)
          emitter.bnez(T3, "upcase_store")
          emitter.nop
          emitter.ori(T2, ZERO, 122)
          emitter.sltu(T3, T2, T1)
          emitter.bnez(T3, "upcase_store")
          emitter.nop
          emitter.addiu(T1, T1, -32)
          emitter.label("upcase_store")
          emitter.sb(T1, 0, T0)
          emitter.addiu(A0, A0, 1)
          emitter.addiu(T0, T0, 1)
          emitter.jump("upcase_copy_loop")
          emitter.nop
          emitter.label("upcase_copy_done")
          emitter.sb(ZERO, 0, T0)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_StringDowncase" # A0 = str_ptr -> V0 = new_str
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "downcase_has_str")
          emitter.nop
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("downcase_has_str")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(A0, 24, SP)
          emitter.move(T0, A0)
          emitter.move(T1, ZERO)
          emitter.label("downcase_len_loop")
          emitter.lbu(T2, 0, T0)
          emitter.beqz(T2, "downcase_len_done")
          emitter.nop
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T0, T0, 1)
          emitter.jump("downcase_len_loop")
          emitter.nop
          emitter.label("downcase_len_done")
          emitter.addiu(A0, T1, 1)
          emitter.call("Citrine_StringAlloc")
          emitter.lw(A0, 24, SP)
          emitter.move(T0, V0)
          emitter.label("downcase_copy_loop")
          emitter.lbu(T1, 0, A0)
          emitter.beqz(T1, "downcase_copy_done")
          emitter.nop
          emitter.ori(T2, ZERO, 65)
          emitter.sltu(T3, T1, T2)
          emitter.bnez(T3, "downcase_store")
          emitter.nop
          emitter.ori(T2, ZERO, 90)
          emitter.sltu(T3, T2, T1)
          emitter.bnez(T3, "downcase_store")
          emitter.nop
          emitter.addiu(T1, T1, 32)
          emitter.label("downcase_store")
          emitter.sb(T1, 0, T0)
          emitter.addiu(A0, A0, 1)
          emitter.addiu(T0, T0, 1)
          emitter.jump("downcase_copy_loop")
          emitter.nop
          emitter.label("downcase_copy_done")
          emitter.sb(ZERO, 0, T0)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_StringStrip" # A0 = str_ptr -> V0 = new_str
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "strip_has_str")
          emitter.nop
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("strip_has_str")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(A0, 16, SP) # keep 16B-aligned base str rooted across Citrine_StringAlloc
          emitter.label("strip_lead_loop")
          emitter.lbu(T1, 0, A0)
          emitter.beqz(T1, "strip_empty")
          emitter.nop
          emitter.ori(T2, ZERO, 32)
          emitter.sltu(T3, T2, T1)
          emitter.bnez(T3, "strip_lead_done")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.jump("strip_lead_loop")
          emitter.nop
          emitter.label("strip_lead_done")
          emitter.move(T0, A0)
          emitter.move(T4, A0)
          emitter.label("strip_find_end")
          emitter.lbu(T1, 0, T0)
          emitter.beqz(T1, "strip_end_found")
          emitter.nop
          emitter.ori(T2, ZERO, 32)
          emitter.sltu(T3, T2, T1)
          emitter.beqz(T3, "strip_trail_ws")
          emitter.nop
          emitter.move(T4, T0)
          emitter.label("strip_trail_ws")
          emitter.addiu(T0, T0, 1)
          emitter.jump("strip_find_end")
          emitter.nop
          emitter.label("strip_end_found")
          emitter.subu(T5, T4, A0)
          emitter.addiu(T5, T5, 1)
          emitter.sw(A0, 24, SP)
          emitter.sw(T5, 20, SP)
          emitter.addiu(A0, T5, 1)
          emitter.call("Citrine_StringAlloc")
          emitter.lw(A0, 24, SP)
          emitter.lw(T5, 20, SP)
          emitter.move(T0, V0)
          emitter.label("strip_copy_loop")
          emitter.beqz(T5, "strip_copy_done")
          emitter.nop
          emitter.lbu(T1, 0, A0)
          emitter.sb(T1, 0, T0)
          emitter.addiu(A0, A0, 1)
          emitter.addiu(T0, T0, 1)
          emitter.addiu(T5, T5, -1)
          emitter.jump("strip_copy_loop")
          emitter.nop
          emitter.label("strip_copy_done")
          emitter.sb(ZERO, 0, T0)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
          emitter.label("strip_empty")
          emitter.ori(A0, ZERO, 4)
          emitter.call("Citrine_StringAlloc")
          emitter.sb(ZERO, 0, V0)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_StringStartsWith" # A0 = str, A1 = prefix -> V0 = (0 or 1)
          emitter.bnez(A0, "sw_a0_ok")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("sw_a0_ok")
          emitter.bnez(A1, "sw_loop")
          emitter.nop
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("sw_loop")
          emitter.lbu(T2, 0, A1)
          emitter.beqz(T2, "sw_match")
          emitter.nop
          emitter.lbu(T1, 0, A0)
          emitter.bne(T1, T2, "sw_no_match")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A1, A1, 1)
          emitter.jump("sw_loop")
          emitter.nop
          emitter.label("sw_match")
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("sw_no_match")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_StringEndsWith" # A0 = str, A1 = suffix -> V0 = (0 or 1)
          emitter.bnez(A0, "ew_a0_ok")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("ew_a0_ok")
          emitter.bnez(A1, "ew_measure")
          emitter.nop
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("ew_measure")
          emitter.move(T2, A0)
          emitter.move(T0, ZERO)
          emitter.label("ew_len0")
          emitter.lbu(T3, 0, T2)
          emitter.beqz(T3, "ew_len0_done")
          emitter.nop
          emitter.addiu(T0, T0, 1)
          emitter.addiu(T2, T2, 1)
          emitter.jump("ew_len0")
          emitter.nop
          emitter.label("ew_len0_done")
          emitter.move(T2, A1)
          emitter.move(T1, ZERO)
          emitter.label("ew_len1")
          emitter.lbu(T3, 0, T2)
          emitter.beqz(T3, "ew_len1_done")
          emitter.nop
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T2, T2, 1)
          emitter.jump("ew_len1")
          emitter.nop
          emitter.label("ew_len1_done")
          emitter.sltu(T3, T0, T1)
          emitter.bnez(T3, "ew_no_match")
          emitter.nop
          emitter.subu(T3, T0, T1)
          emitter.addu(A0, A0, T3)
          emitter.label("ew_cmp_loop")
          emitter.lbu(T2, 0, A1)
          emitter.beqz(T2, "ew_match")
          emitter.nop
          emitter.lbu(T3, 0, A0)
          emitter.bne(T2, T3, "ew_no_match")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A1, A1, 1)
          emitter.jump("ew_cmp_loop")
          emitter.nop
          emitter.label("ew_match")
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("ew_no_match")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_StringIncludes" # A0 = str, A1 = needle -> V0 = (0 or 1)
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "inc_no_match")
          emitter.nop
          emitter.sltu(T1, A1, T0)
          emitter.bnez(T1, "inc_no_match")
          emitter.nop
          emitter.label("inc_needle_chk")
          emitter.lbu(T2, 0, A1)
          emitter.bnez(T2, "inc_outer_loop")
          emitter.nop
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("inc_outer_loop")
          emitter.lbu(T1, 0, A0)
          emitter.beqz(T1, "inc_no_match")
          emitter.nop
          emitter.bne(T1, T2, "inc_next_char")
          emitter.nop
          emitter.move(T3, A0)
          emitter.move(T4, A1)
          emitter.label("inc_sub_cmp")
          emitter.lbu(T6, 0, T4)
          emitter.beqz(T6, "inc_match")
          emitter.nop
          emitter.lbu(T5, 0, T3)
          emitter.bne(T5, T6, "inc_next_char")
          emitter.nop
          emitter.addiu(T3, T3, 1)
          emitter.addiu(T4, T4, 1)
          emitter.jump("inc_sub_cmp")
          emitter.nop
          emitter.label("inc_next_char")
          emitter.addiu(A0, A0, 1)
          emitter.jump("inc_outer_loop")
          emitter.nop
          emitter.label("inc_match")
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("inc_no_match")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_StringConcat" # A0 = s1, A1 = s2 -> V0 = result_str
          # Guard against invalid pointers (< 0x00100000)
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "concat_a0_valid")
          emitter.nop
          # A0 is invalid (< 0x00100000). Check A1:
          emitter.sltu(T2, A1, T0)
          emitter.bnez(T2, "concat_both_invalid")
          emitter.nop
          emitter.move(V0, A1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("concat_both_invalid")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop

          emitter.label("concat_a0_valid")
          # A0 is valid. Check A1:
          emitter.sltu(T2, A1, T0)
          emitter.beqz(T2, "concat_both_ok")
          emitter.nop
          # A1 is invalid, return A0
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop

          emitter.label("concat_both_ok")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)
          emitter.move(S0, A0)
          emitter.move(S1, A1)

          # Measure s1 length
          emitter.move(T0, S0)
          emitter.move(T1, ZERO)
          emitter.label("concat_len1_loop")
          emitter.lbu(T2, 0, T0)
          emitter.beqz(T2, "concat_len1_done")
          emitter.nop
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T0, T0, 1)
          emitter.jump("concat_len1_loop")
          emitter.nop
          emitter.label("concat_len1_done")

          # Measure s2 length
          emitter.move(T0, S1)
          emitter.move(T3, ZERO)
          emitter.label("concat_len2_loop")
          emitter.lbu(T2, 0, T0)
          emitter.beqz(T2, "concat_len2_done")
          emitter.nop
          emitter.addiu(T3, T3, 1)
          emitter.addiu(T0, T0, 1)
          emitter.jump("concat_len2_loop")
          emitter.nop
          emitter.label("concat_len2_done")

          # Total buffer size = len1 + len2 + 1
          emitter.addu(A0, T1, T3)
          emitter.addiu(A0, A0, 1)
          emitter.call("Citrine_StringAlloc")

          # Destination pointer in V0 -> copy to T0
          emitter.move(T0, V0)
          emitter.move(S2, V0) # preserve result in S2

          # Copy s1
          emitter.move(T1, S0)
          emitter.label("concat_copy1_loop")
          emitter.lbu(T2, 0, T1)
          emitter.beqz(T2, "concat_copy1_done")
          emitter.nop
          emitter.sb(T2, 0, T0)
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T0, T0, 1)
          emitter.jump("concat_copy1_loop")
          emitter.nop
          emitter.label("concat_copy1_done")

          # Copy s2
          emitter.move(T1, S1)
          emitter.label("concat_copy2_loop")
          emitter.lbu(T2, 0, T1)
          emitter.beqz(T2, "concat_copy2_done")
          emitter.nop
          emitter.sb(T2, 0, T0)
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T0, T0, 1)
          emitter.jump("concat_copy2_loop")
          emitter.nop
          emitter.label("concat_copy2_done")

          # Null terminate
          emitter.sb(ZERO, 0, T0)

          emitter.move(V0, S2)
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_StrBufBegin"
          emitter.lui(T0, 0x7000)
          emitter.lw(T2, 0xA0, T0)
          emitter.bnez(T2, "sbb_scr_ok")
          emitter.nop
          emitter.lui(T2, 0x0040)
          emitter.label("sbb_scr_ok")
          emitter.addiu(V0, T2, 16)
          emitter.lui(T3, 0x0048)
          emitter.addiu(T3, T3, -80) # < 0x0047FFB0
          emitter.sltu(T4, V0, T3)
          emitter.bnez(T4, "sbb_store")
          emitter.nop
          # Emergency .bss fallback buffer (0x002BFA00..0x002BFE7F) when Scratch is full
          emitter.lui(V0, 0x002B)
          emitter.ori(V0, V0, 0xFA00)
          emitter.label("sbb_store")
          emitter.sw(V0, 0xF8, T0)   # SPRAM_STRBUF_BASE
          emitter.sw(ZERO, 0xFC, T0) # SPRAM_STRBUF_LEN
          emitter.sb(ZERO, 0, V0)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_StrBufAppendStr" # A0 = str_ptr -> appends bytes to active Scratch StringBuilder
          emitter.lui(T1, 0x0010)
          emitter.sltu(T1, A0, T1)
          emitter.bnez(T1, "sbas_ret")
          emitter.nop
          emitter.lui(T0, 0x7000)
          emitter.lw(T2, 0xF8, T0) # base
          emitter.beqz(T2, "sbas_ret")
          emitter.nop
          emitter.lw(T3, 0xFC, T0) # len
          emitter.addu(T4, T2, T3) # dst = base + len
          emitter.lui(T5, 0x0040)
          emitter.sltu(T6, T2, T5)
          emitter.bnez(T6, "sbas_bss_lim")
          emitter.nop
          emitter.lui(T5, 0x0048)
          emitter.addiu(T5, T5, -17) # 0x0047FFEF (preserves 0x0047FFF0 canary even with NUL!)
          emitter.jump("sbas_loop")
          emitter.nop
          emitter.label("sbas_bss_lim")
          emitter.lui(T5, 0x002B)
          emitter.ori(T5, T5, 0xFE7E)
          emitter.label("sbas_loop")
          emitter.lbu(T6, 0, A0)
          emitter.beqz(T6, "sbas_done")
          emitter.nop
          emitter.sltu(T7, T4, T5)
          emitter.beqz(T7, "sbas_done")
          emitter.nop
          emitter.sb(T6, 0, T4)
          emitter.addiu(A0, A0, 1)
          emitter.addiu(T4, T4, 1)
          emitter.jump("sbas_loop")
          emitter.nop
          emitter.label("sbas_done")
          emitter.sb(ZERO, 0, T4)
          emitter.subu(T3, T4, T2)
          emitter.sw(T3, 0xFC, T0)
          emitter.label("sbas_ret")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_StrBufAppendVal" # A0 = val, A1 = hint (0=Int32, 1=Float32, 2=Bool, 3=Nil, 4=Poly, 5=Int32?, 6=Char)
          emitter.ori(T3, ZERO, 5)
          emitter.bne(A1, T3, "sbav_chk_char")
          emitter.nop
          emitter.lui(T4, 0x8000)
          emitter.beq(A0, T4, "sbav_nil_ret")
          emitter.nop
          emitter.move(A1, ZERO)
          emitter.jump("sbav_fmt")
          emitter.nop
          emitter.label("sbav_chk_char")
          emitter.ori(T3, ZERO, 6)
          emitter.bne(A1, T3, "sbav_fmt")
          emitter.nop
          emitter.andi(T4, A0, 0xFF)
          emitter.beqz(T4, "sbav_nil_ret")
          emitter.nop
          emitter.lui(T0, 0x7000)
          emitter.ori(T0, T0, 0x0300)
          emitter.sb(T4, 0, T0)
          emitter.sb(ZERO, 1, T0)
          emitter.move(A0, T0)
          emitter.jump("Citrine_StrBufAppendStr")
          emitter.nop
          emitter.label("sbav_fmt")
          emitter.addiu(SP, SP, -16)
          emitter.sw(RA, 12, SP)
          emitter.call("ts_format_to_ptr")
          emitter.lw(RA, 12, SP)
          emitter.addiu(SP, SP, 16)
          emitter.move(A0, V0)
          emitter.jump("Citrine_StrBufAppendStr")
          emitter.nop
          emitter.label("sbav_nil_ret")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_StrBufFinishHeap" # Finalizes active Scratch StringBuilder into 1 exact-sized Atomic Heap String
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.lui(T0, 0x7000)
          emitter.lw(S0, 0xF8, T0) # base
          emitter.lw(S1, 0xFC, T0) # len
          emitter.addiu(A0, S1, 1)
          emitter.call("Citrine_StringAlloc")
          emitter.beqz(S0, "sbfh_empty")
          emitter.nop
          emitter.move(T1, S0)
          emitter.move(T2, V0)
          emitter.move(T3, S1)
          emitter.label("sbfh_cpy")
          emitter.blez(T3, "sbfh_nul")
          emitter.nop
          emitter.lbu(T4, 0, T1)
          emitter.sb(T4, 0, T2)
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T2, T2, 1)
          emitter.addiu(T3, T3, -1)
          emitter.jump("sbfh_cpy")
          emitter.nop
          emitter.label("sbfh_nul")
          emitter.sb(ZERO, 0, T2)
          emitter.jump("sbfh_done")
          emitter.nop
          emitter.label("sbfh_empty")
          emitter.sb(ZERO, 0, V0)
          emitter.label("sbfh_done")
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_StrBufFinishScratch" # Finalizes active StringBuilder in-place in Tier-1 Scratch (0 Heap B!)
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0xF4, T0) # only stay in Tier-1 Scratch after first BeginDrawing freezes post-init mark!
          emitter.beqz(T1, "sbfs_fallback_heap")
          emitter.nop
          emitter.lw(V0, 0xF8, T0) # base
          emitter.lw(T2, 0xFC, T0) # len
          emitter.lui(T3, 0x0040)
          emitter.sltu(T3, V0, T3)
          emitter.bnez(T3, "sbfs_fallback_heap")
          emitter.nop
          emitter.addiu(T4, T2, 16) # (len + 1 + 15) & ~15
          emitter.addiu(T5, ZERO, -16)
          emitter.and_(T4, T4, T5)
          emitter.addu(T6, V0, T4) # next_scratch_ptr
          emitter.lui(T7, 0x0048)
          emitter.addiu(T7, T7, -15) # 0x0047FFF1 -> T6 <= 0x0047FFF0!
          emitter.sltu(T7, T6, T7)
          emitter.beqz(T7, "sbfs_fallback_heap")
          emitter.nop
          emitter.li(T7, Citrine::Runtime::ObjectLayout::MAGIC_ALIVE)
          emitter.sw(T7, -16, V0)
          emitter.sw(T4, -12, V0)
          emitter.lui(T7, 0x8000)
          emitter.ori(T7, T7, 0xF005)
          emitter.sw(T7, -8, V0)
          emitter.sw(T2, -4, V0)
          emitter.addu(T7, V0, T2)
          emitter.sb(ZERO, 0, T7)
          emitter.sw(T6, 0xA0, T0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("sbfs_fallback_heap")
          emitter.jump("Citrine_StrBufFinishHeap")
          emitter.nop
        when "Citrine_StringSplit" # A0 = str, A1 = delim (String ptr, ASCII Char 1..255, or 0 for ' ') -> V0 = Array(String)
          emitter.addiu(SP, SP, -64)
          emitter.sw(RA, 60, SP)
          emitter.sw(S0, 56, SP) # cur_str
          emitter.sw(S1, 52, SP) # delim
          emitter.sw(S2, 48, SP) # result_arr
          emitter.sw(S3, 44, SP) # delim_len
          emitter.sw(S4, 40, SP) # seg_end
          emitter.sw(A0, 16, SP) # keep 16B-aligned base str rooted across Citrine_StringAlloc

          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.ori(A0, ZERO, 4)
          emitter.call("Citrine_ArrayNew")
          emitter.move(S2, V0)

          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, S0, T0)
          emitter.bnez(T1, "split_ret")
          emitter.nop

          # Measure delim_len in S3 (if S1 < 0x00100000, treat 0 as ' ' and 1..255 as 1-byte Char delimiter!)
          emitter.move(S3, ZERO)
          emitter.sltu(T1, S1, T0)
          emitter.beqz(T1, "split_measure_ptr")
          emitter.nop
          emitter.andi(T2, S1, 0xFF)
          emitter.bnez(T2, "split_char_ready")
          emitter.nop
          emitter.ori(T2, ZERO, 0x20) # default ' '
          emitter.label("split_char_ready")
          emitter.sb(T2, 24, SP)
          emitter.sb(ZERO, 25, SP)
          emitter.addiu(S1, SP, 24)
          emitter.ori(S3, ZERO, 1)
          emitter.jump("split_seg_loop")
          emitter.nop

          emitter.label("split_measure_ptr")
          emitter.move(T2, S1)
          emitter.label("split_dlen_loop")
          emitter.lbu(T3, 0, T2)
          emitter.beqz(T3, "split_dlen_done")
          emitter.nop
          emitter.addiu(S3, S3, 1)
          emitter.addiu(T2, T2, 1)
          emitter.jump("split_dlen_loop")
          emitter.nop
          emitter.label("split_dlen_done")

          # If delim_len == 0, return single-element array [str]
          emitter.bnez(S3, "split_seg_loop")
          emitter.nop
          emitter.move(A0, S2)
          emitter.move(A1, S0)
          emitter.call("Citrine_ArrayPush")
          emitter.jump("split_ret")
          emitter.nop

          emitter.label("split_seg_loop")
          emitter.move(S4, S0) # scan ptr
          emitter.label("split_find_delim")
          emitter.lbu(T0, 0, S4)
          emitter.beqz(T0, "split_emit_last")
          emitter.nop
          # Compare S3 bytes at S4 against S1
          emitter.move(T1, S4)
          emitter.move(T2, S1)
          emitter.move(T3, S3)
          emitter.label("split_cmp_delim")
          emitter.beqz(T3, "split_found_delim")
          emitter.nop
          emitter.lbu(T4, 0, T1)
          emitter.lbu(T5, 0, T2)
          emitter.bne(T4, T5, "split_adv_scan")
          emitter.nop
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T2, T2, 1)
          emitter.addiu(T3, T3, -1)
          emitter.jump("split_cmp_delim")
          emitter.nop

          emitter.label("split_adv_scan")
          emitter.addiu(S4, S4, 1)
          emitter.jump("split_find_delim")
          emitter.nop

          emitter.label("split_found_delim")
          # Allocate substring S0..S4 (len = S4 - S0)
          emitter.subu(T6, S4, S0)
          emitter.sw(T6, 20, SP)
          emitter.addiu(A0, T6, 1)
          emitter.call("Citrine_StringAlloc")
          emitter.lw(T6, 20, SP)
          emitter.move(T0, S0)
          emitter.move(T1, V0)
          emitter.label("split_cpy_seg")
          emitter.beqz(T6, "split_cpy_seg_done")
          emitter.nop
          emitter.lbu(T2, 0, T0)
          emitter.sb(T2, 0, T1)
          emitter.addiu(T0, T0, 1)
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T6, T6, -1)
          emitter.jump("split_cpy_seg")
          emitter.nop
          emitter.label("split_cpy_seg_done")
          emitter.sb(ZERO, 0, T1)
          emitter.move(A0, S2)
          emitter.move(A1, V0)
          emitter.call("Citrine_ArrayPush")
          emitter.addu(S0, S4, S3) # advance past delimiter
          emitter.jump("split_seg_loop")
          emitter.nop

          emitter.label("split_emit_last")
          emitter.subu(T6, S4, S0)
          emitter.sw(T6, 20, SP)
          emitter.addiu(A0, T6, 1)
          emitter.call("Citrine_StringAlloc")
          emitter.lw(T6, 20, SP)
          emitter.move(T0, S0)
          emitter.move(T1, V0)
          emitter.label("split_cpy_last")
          emitter.beqz(T6, "split_cpy_last_done")
          emitter.nop
          emitter.lbu(T2, 0, T0)
          emitter.sb(T2, 0, T1)
          emitter.addiu(T0, T0, 1)
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T6, T6, -1)
          emitter.jump("split_cpy_last")
          emitter.nop
          emitter.label("split_cpy_last_done")
          emitter.sb(ZERO, 0, T1)
          emitter.move(A0, S2)
          emitter.move(A1, V0)
          emitter.call("Citrine_ArrayPush")

          emitter.label("split_ret")
          emitter.move(V0, S2)
          emitter.lw(S4, 40, SP)
          emitter.lw(S3, 44, SP)
          emitter.lw(S2, 48, SP)
          emitter.lw(S1, 52, SP)
          emitter.lw(S0, 56, SP)
          emitter.lw(RA, 60, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 64)
        when "Citrine_StringByteAt" # A0 = str, A1 = idx -> V0 = byte (0 if out of bounds)
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "sba_zero")
          emitter.nop
          # Measure length
          emitter.move(T2, A0)
          emitter.move(T3, ZERO)
          emitter.label("sba_len_loop")
          emitter.lbu(T4, 0, T2)
          emitter.beqz(T4, "sba_len_done")
          emitter.nop
          emitter.addiu(T3, T3, 1)
          emitter.addiu(T2, T2, 1)
          emitter.jump("sba_len_loop")
          emitter.nop
          emitter.label("sba_len_done")
          emitter.bgez(A1, "sba_chk")
          emitter.nop
          emitter.addu(A1, A1, T3)
          emitter.label("sba_chk")
          emitter.sltu(T4, A1, T3)
          emitter.beqz(T4, "sba_zero")
          emitter.nop
          emitter.addu(T2, A0, A1)
          emitter.lbu(V0, 0, T2)
          emitter.jr(RA)
          emitter.nop
          emitter.label("sba_zero")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_StringSlice" # A0 = str, A1 = start, A2 = count -> V0 = substring
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP) # str
          emitter.sw(S1, 20, SP) # start
          emitter.sw(S2, 16, SP) # count
          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.move(S2, A2)

          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, S0, T0)
          emitter.bnez(T1, "ssl_empty")
          emitter.nop
          emitter.move(T2, S0)
          emitter.move(T3, ZERO) # len
          emitter.label("ssl_len_loop")
          emitter.lbu(T4, 0, T2)
          emitter.beqz(T4, "ssl_len_done")
          emitter.nop
          emitter.addiu(T3, T3, 1)
          emitter.addiu(T2, T2, 1)
          emitter.jump("ssl_len_loop")
          emitter.nop
          emitter.label("ssl_len_done")

          emitter.bgez(S1, "ssl_pos_start")
          emitter.nop
          emitter.addu(S1, S1, T3)
          emitter.label("ssl_pos_start")
          emitter.bltz(S1, "ssl_empty")
          emitter.nop
          emitter.sltu(T4, T3, S1) # len < start?
          emitter.bnez(T4, "ssl_empty")
          emitter.nop
          emitter.blez(S2, "ssl_empty")
          emitter.nop
          emitter.subu(T5, T3, S1) # max_avail = len - start
          emitter.sltu(T4, T5, S2)
          emitter.beqz(T4, "ssl_cnt_ok")
          emitter.nop
          emitter.move(S2, T5)
          emitter.label("ssl_cnt_ok")

          emitter.addiu(A0, S2, 1)
          emitter.call("Citrine_StringAlloc")
          emitter.addu(T0, S0, S1)
          emitter.move(T1, V0)
          emitter.move(T2, S2)
          emitter.label("ssl_cpy")
          emitter.blez(T2, "ssl_cpy_done")
          emitter.nop
          emitter.lbu(T3, 0, T0)
          emitter.sb(T3, 0, T1)
          emitter.addiu(T0, T0, 1)
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T2, T2, -1)
          emitter.jump("ssl_cpy")
          emitter.nop
          emitter.label("ssl_cpy_done")
          emitter.sb(ZERO, 0, T1)
          emitter.jump("ssl_ret")
          emitter.nop

          emitter.label("ssl_empty")
          emitter.ori(A0, ZERO, 1)
          emitter.call("Citrine_StringAlloc")
          emitter.sb(ZERO, 0, V0)

          emitter.label("ssl_ret")
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_StringChomp" # A0 = str -> V0 = chomped str
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "schp_ok")
          emitter.nop
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("schp_ok")
          emitter.move(T2, A0)
          emitter.move(T3, ZERO)
          emitter.label("schp_len")
          emitter.lbu(T4, 0, T2)
          emitter.beqz(T4, "schp_trim")
          emitter.nop
          emitter.addiu(T3, T3, 1)
          emitter.addiu(T2, T2, 1)
          emitter.jump("schp_len")
          emitter.nop
          emitter.label("schp_trim")
          emitter.blez(T3, "schp_slice")
          emitter.nop
          emitter.addiu(T5, T2, -1)
          emitter.lbu(T4, 0, T5)
          emitter.ori(T6, ZERO, 10) # '\n'
          emitter.bne(T4, T6, "schp_chk_cr")
          emitter.nop
          emitter.addiu(T3, T3, -1)
          emitter.addiu(T2, T2, -1)
          emitter.blez(T3, "schp_slice")
          emitter.nop
          emitter.label("schp_chk_cr")
          emitter.addiu(T5, T2, -1)
          emitter.lbu(T4, 0, T5)
          emitter.ori(T6, ZERO, 13) # '\r'
          emitter.bne(T4, T6, "schp_slice")
          emitter.nop
          emitter.addiu(T3, T3, -1)
          emitter.label("schp_slice")
          emitter.move(A1, ZERO)
          emitter.move(A2, T3)
          emitter.jump("Citrine_StringSlice")
          emitter.nop
        when "Citrine_StringReplace" # A0 = str, A1 = old_sub, A2 = new_sub -> V0 = replaced str
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # cur_str
          emitter.sw(S1, 36, SP) # old_sub
          emitter.sw(S2, 32, SP) # new_sub
          emitter.sw(S3, 28, SP) # io
          emitter.sw(S4, 24, SP) # old_len

          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.move(S2, A2)

          # Measure old_len
          emitter.move(S4, ZERO)
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, S0, T0)
          emitter.bnez(T1, "srpl_ret_orig")
          emitter.nop
          emitter.sltu(T1, S1, T0)
          emitter.bnez(T1, "srpl_ret_orig")
          emitter.nop
          emitter.move(T2, S1)
          emitter.label("srpl_olen")
          emitter.lbu(T3, 0, T2)
          emitter.beqz(T3, "srpl_olen_done")
          emitter.nop
          emitter.addiu(S4, S4, 1)
          emitter.addiu(T2, T2, 1)
          emitter.jump("srpl_olen")
          emitter.nop
          emitter.label("srpl_olen_done")
          emitter.blez(S4, "srpl_ret_orig")
          emitter.nop

          emitter.ori(A0, ZERO, 64)
          emitter.call("Citrine_MemoryIONew")
          emitter.move(S3, V0)

          emitter.label("srpl_scan")
          emitter.lbu(T0, 0, S0)
          emitter.beqz(T0, "srpl_finish")
          emitter.nop
          # Compare S4 bytes at S0 against S1
          emitter.move(T1, S0)
          emitter.move(T2, S1)
          emitter.move(T3, S4)
          emitter.label("srpl_cmp")
          emitter.beqz(T3, "srpl_matched")
          emitter.nop
          emitter.lbu(T4, 0, T1)
          emitter.lbu(T5, 0, T2)
          emitter.bne(T4, T5, "srpl_nomatch")
          emitter.nop
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T2, T2, 1)
          emitter.addiu(T3, T3, -1)
          emitter.jump("srpl_cmp")
          emitter.nop

          emitter.label("srpl_matched")
          emitter.move(A0, S3)
          emitter.move(A1, S2)
          emitter.call("Citrine_MemoryIOWrite")
          emitter.addu(S0, S0, S4)
          emitter.jump("srpl_scan")
          emitter.nop

          emitter.label("srpl_nomatch")
          emitter.move(A0, S3)
          emitter.lbu(A1, 0, S0)
          emitter.call("Citrine_MemoryIOWriteByte")
          emitter.addiu(S0, S0, 1)
          emitter.jump("srpl_scan")
          emitter.nop

          emitter.label("srpl_finish")
          emitter.move(A0, S3)
          emitter.call("Citrine_MemoryIOToS")
          emitter.jump("srpl_exit")
          emitter.nop

          emitter.label("srpl_ret_orig")
          emitter.move(V0, S0)

          emitter.label("srpl_exit")
          emitter.lw(S4, 24, SP)
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        else
          return emit_value_format_stub(sname, emitter, profile) || emit_regex_stub(sname, emitter, profile)
        end
        true
      end
    end
  end
end
