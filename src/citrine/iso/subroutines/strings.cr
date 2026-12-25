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
          emitter.sw(S0, -4, V0)      # byte_len (matches .rodata -4(ptr) layout!)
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
        when "Citrine_ValEq" # A0 = v1, A1 = v2 -> V0 = 1 if equal (String content + Value struct structural ==), else 0
          emitter.beq(A0, A1, "valeq_yes")
          emitter.nop
          emitter.lui(T0, 0x0040)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "valeq_no")
          emitter.nop
          emitter.sltu(T1, A1, T0)
          emitter.bnez(T1, "valeq_no")
          emitter.nop

          # Classify A0 -> T8 (1 = String, 2 = Value Struct, 0 = other)
          emitter.move(T8, ZERO)
          emitter.lui(T0, 0x0048)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "valeq_a0_scr")
          emitter.nop
          emitter.lui(T0, 0x0050)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "valeq_no")
          emitter.nop
          emitter.lui(T0, 0x0080)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "valeq_a0_str")
          emitter.nop
          emitter.lui(T0, 0x00A0)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "valeq_no")
          emitter.nop
          emitter.lui(T0, 0x01C0)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "valeq_a0_spram")
          emitter.nop
          # Heap chunk check for A0
          emitter.andi(T1, A0, 0xF)
          emitter.bnez(T1, "valeq_no")
          emitter.nop
          emitter.lw(T2, -16, A0)
          emitter.li(T3, 0xC172A11E_u32)
          emitter.bne(T2, T3, "valeq_no")
          emitter.nop
          emitter.lw(T2, -8, A0)
          emitter.andi(T3, T2, 0xFFFF)
          emitter.ori(T4, ZERO, 0xF005)
          emitter.beq(T3, T4, "valeq_a0_str")
          emitter.nop
          emitter.ori(T4, ZERO, 0xF006) # Array / Tuple
          emitter.beq(T3, T4, "valeq_a0_arr")
          emitter.nop
          emitter.ori(T4, ZERO, 0xF007) # StaticArray
          emitter.beq(T3, T4, "valeq_a0_arr")
          emitter.nop
          emitter.ori(T4, ZERO, 0xF024) # Hash / NamedTuple
          emitter.beq(T3, T4, "valeq_a0_hash")
          emitter.nop
          emitter.ori(T4, ZERO, 0xF020) # Vector2
          emitter.beq(T3, T4, "valeq_a0_struct")
          emitter.nop
          emitter.lui(T4, 0x2000) # FLAG_IS_STRUCT
          emitter.and_(T4, T2, T4)
          emitter.bnez(T4, "valeq_a0_struct")
          emitter.nop
          emitter.jump("valeq_no")
          emitter.nop

          emitter.label("valeq_a0_arr")
          emitter.ori(T8, ZERO, 3)
          emitter.jump("valeq_chk_a1")
          emitter.nop

          emitter.label("valeq_a0_hash")
          emitter.ori(T8, ZERO, 4)
          emitter.jump("valeq_chk_a1")
          emitter.nop

          emitter.label("valeq_a0_scr")
          emitter.andi(T1, A0, 0xF)
          emitter.bnez(T1, "valeq_no")
          emitter.nop
          emitter.lw(T2, -16, A0)
          emitter.li(T3, 0xC172A11E_u32)
          emitter.bne(T2, T3, "valeq_no")
          emitter.nop
          emitter.label("valeq_a0_struct")
          emitter.ori(T8, ZERO, 2)
          emitter.jump("valeq_chk_a1")
          emitter.nop

          emitter.label("valeq_a0_spram")
          emitter.lui(T0, 0x7000)
          emitter.ori(T0, T0, 0x0300)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "valeq_no")
          emitter.nop
          emitter.lui(T0, 0x7000)
          emitter.ori(T0, T0, 0x03C0)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "valeq_no")
          emitter.nop
          emitter.label("valeq_a0_str")
          emitter.ori(T8, ZERO, 1)

          # Classify A1 -> T9 (1 = String, 2 = Value Struct)
          emitter.label("valeq_chk_a1")
          emitter.move(T9, ZERO)
          emitter.lui(T0, 0x0048)
          emitter.sltu(T1, A1, T0)
          emitter.bnez(T1, "valeq_a1_scr")
          emitter.nop
          emitter.lui(T0, 0x0050)
          emitter.sltu(T1, A1, T0)
          emitter.bnez(T1, "valeq_no")
          emitter.nop
          emitter.lui(T0, 0x0080)
          emitter.sltu(T1, A1, T0)
          emitter.bnez(T1, "valeq_a1_str")
          emitter.nop
          emitter.lui(T0, 0x00A0)
          emitter.sltu(T1, A1, T0)
          emitter.bnez(T1, "valeq_no")
          emitter.nop
          emitter.lui(T0, 0x01C0)
          emitter.sltu(T1, A1, T0)
          emitter.beqz(T1, "valeq_a1_spram")
          emitter.nop
          emitter.andi(T1, A1, 0xF)
          emitter.bnez(T1, "valeq_no")
          emitter.nop
          emitter.lw(T2, -16, A1)
          emitter.li(T3, 0xC172A11E_u32)
          emitter.bne(T2, T3, "valeq_no")
          emitter.nop
          emitter.lw(T2, -8, A1)
          emitter.andi(T3, T2, 0xFFFF)
          emitter.ori(T4, ZERO, 0xF005)
          emitter.beq(T3, T4, "valeq_a1_str")
          emitter.nop
          emitter.ori(T4, ZERO, 0xF006)
          emitter.beq(T3, T4, "valeq_a1_arr")
          emitter.nop
          emitter.ori(T4, ZERO, 0xF007)
          emitter.beq(T3, T4, "valeq_a1_arr")
          emitter.nop
          emitter.ori(T4, ZERO, 0xF024)
          emitter.beq(T3, T4, "valeq_a1_hash")
          emitter.nop
          emitter.ori(T4, ZERO, 0xF020)
          emitter.beq(T3, T4, "valeq_a1_struct")
          emitter.nop
          emitter.lui(T4, 0x2000)
          emitter.and_(T4, T2, T4)
          emitter.bnez(T4, "valeq_a1_struct")
          emitter.nop
          emitter.jump("valeq_no")
          emitter.nop

          emitter.label("valeq_a1_arr")
          emitter.ori(T9, ZERO, 3)
          emitter.jump("valeq_dispatch")
          emitter.nop

          emitter.label("valeq_a1_hash")
          emitter.ori(T9, ZERO, 4)
          emitter.jump("valeq_dispatch")
          emitter.nop

          emitter.label("valeq_a1_scr")
          emitter.andi(T1, A1, 0xF)
          emitter.bnez(T1, "valeq_no")
          emitter.nop
          emitter.lw(T2, -16, A1)
          emitter.li(T3, 0xC172A11E_u32)
          emitter.bne(T2, T3, "valeq_no")
          emitter.nop
          emitter.label("valeq_a1_struct")
          emitter.ori(T9, ZERO, 2)
          emitter.jump("valeq_dispatch")
          emitter.nop

          emitter.label("valeq_a1_spram")
          emitter.lui(T0, 0x7000)
          emitter.ori(T0, T0, 0x0300)
          emitter.sltu(T1, A1, T0)
          emitter.bnez(T1, "valeq_no")
          emitter.nop
          emitter.lui(T0, 0x7000)
          emitter.ori(T0, T0, 0x03C0)
          emitter.sltu(T1, A1, T0)
          emitter.beqz(T1, "valeq_no")
          emitter.nop
          emitter.label("valeq_a1_str")
          emitter.ori(T9, ZERO, 1)

          emitter.label("valeq_dispatch")
          emitter.bne(T8, T9, "valeq_no")
          emitter.nop
          emitter.ori(T0, ZERO, 1)
          emitter.beq(T8, T0, "valeq_do_strcmp")
          emitter.nop
          emitter.ori(T0, ZERO, 3)
          emitter.beq(T8, T0, "valeq_do_arrcmp")
          emitter.nop
          emitter.ori(T0, ZERO, 4)
          emitter.beq(T8, T0, "valeq_do_hashcmp")
          emitter.nop

          # Structural Value Struct equality: compare class_id and all field_count fields recursively!
          emitter.lw(T2, -8, A0)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.lw(T3, -8, A1)
          emitter.andi(T3, T3, 0xFFFF)
          emitter.bne(T2, T3, "valeq_no")
          emitter.nop
          emitter.lw(T4, -4, A0) # field_count
          emitter.blez(T4, "valeq_yes")
          emitter.nop
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)
          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.move(S2, T4)
          emitter.label("valeq_struct_loop")
          emitter.blez(S2, "valeq_struct_yes")
          emitter.nop
          emitter.lw(A0, 0, S0)
          emitter.lw(A1, 0, S1)
          emitter.call("Citrine_ValEq")
          emitter.beqz(V0, "valeq_struct_no")
          emitter.nop
          emitter.addiu(S0, S0, 4)
          emitter.addiu(S1, S1, 4)
          emitter.addiu(S2, S2, -1)
          emitter.jump("valeq_struct_loop")
          emitter.nop

          emitter.label("valeq_struct_yes")
          emitter.ori(V0, ZERO, 1)
          emitter.jump("valeq_struct_ret")
          emitter.nop
          emitter.label("valeq_struct_no")
          emitter.move(V0, ZERO)
          emitter.label("valeq_struct_ret")
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)

          emitter.label("valeq_do_arrcmp")
          emitter.lw(T2, 0, A0) # size_a
          emitter.lw(T3, 0, A1) # size_b
          emitter.bne(T2, T3, "valeq_no")
          emitter.nop
          emitter.blez(T2, "valeq_yes")
          emitter.nop
          emitter.lw(T4, 8, A0) # data_a
          emitter.lw(T5, 8, A1) # data_b
          emitter.beqz(T4, "valeq_no")
          emitter.nop
          emitter.beqz(T5, "valeq_no")
          emitter.nop
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)
          emitter.move(S0, T4)
          emitter.move(S1, T5)
          emitter.move(S2, T2)
          emitter.jump("valeq_struct_loop")
          emitter.nop

          emitter.label("valeq_do_hashcmp")
          emitter.lw(T2, 0, A0) # size_a
          emitter.lw(T3, 0, A1) # size_b
          emitter.bne(T2, T3, "valeq_no")
          emitter.nop
          emitter.blez(T2, "valeq_yes")
          emitter.nop
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # hash_a
          emitter.sw(S1, 36, SP) # hash_b
          emitter.sw(S2, 32, SP) # cap_a
          emitter.sw(S3, 28, SP) # slot_idx
          emitter.sw(S4, 24, SP) # val_a
          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.lw(S2, 4, S0)
          emitter.move(S3, ZERO)
          emitter.label("valeq_hash_loop")
          emitter.sltu(T0, S3, S2)
          emitter.beqz(T0, "valeq_hash_yes")
          emitter.nop
          emitter.lw(T1, 8, S0)
          emitter.sll(T2, S3, 4)
          emitter.addu(T1, T1, T2)
          emitter.lw(T3, 0, T1) # state
          emitter.ori(T4, ZERO, 1)
          emitter.bne(T3, T4, "valeq_hash_next")
          emitter.nop
          emitter.lw(A1, 8, T1)  # key
          emitter.lw(S4, 12, T1) # val_a
          emitter.sw(A1, 16, SP)
          emitter.move(A0, S1)
          emitter.call("Citrine_HashHasKey")
          emitter.beqz(V0, "valeq_hash_no")
          emitter.nop
          emitter.move(A0, S1)
          emitter.lw(A1, 16, SP)
          emitter.call("Citrine_HashGet")
          emitter.move(A0, S4)
          emitter.move(A1, V0)
          emitter.call("Citrine_ValEq")
          emitter.beqz(V0, "valeq_hash_no")
          emitter.nop
          emitter.label("valeq_hash_next")
          emitter.addiu(S3, S3, 1)
          emitter.jump("valeq_hash_loop")
          emitter.nop
          emitter.label("valeq_hash_yes")
          emitter.ori(V0, ZERO, 1)
          emitter.jump("valeq_hash_ret")
          emitter.nop
          emitter.label("valeq_hash_no")
          emitter.move(V0, ZERO)
          emitter.label("valeq_hash_ret")
          emitter.lw(S4, 24, SP)
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)

          emitter.label("valeq_do_strcmp")
          emitter.jump("Citrine_StrCmp")
          emitter.nop

          emitter.label("valeq_yes")
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop

          emitter.label("valeq_no")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_ToString" # A0 = val, A1 = hint (0=Int32, 1=Float32, 2=Bool, 3=Nil, 4=Polymorphic Object) -> V0 = GC Heap Atomic String
          emitter.lui(T0, 0x7000)
          emitter.ori(T0, T0, 0x0300) # 32-byte temporary formatting buffer at 0x70000300

          # Hint 4: Polymorphic Object — return A0 directly if it is a .rodata or Heap String (0xF005)!
          emitter.ori(T3, ZERO, 4)
          emitter.bne(A1, T3, "ts_chk_nil")
          emitter.nop
          emitter.lui(T4, 0x0050)
          emitter.sltu(T5, A0, T4)
          emitter.bnez(T5, "ts_int_entry")
          emitter.nop
          emitter.lui(T4, 0x0080)
          emitter.sltu(T5, A0, T4)
          emitter.beqz(T5, "ts_poly_chk_heap")
          emitter.nop
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("ts_poly_chk_heap")
          emitter.andi(T5, A0, 0xF)
          emitter.bnez(T5, "ts_int_entry")
          emitter.nop
          emitter.lui(T4, 0x00A0)
          emitter.sltu(T5, A0, T4)
          emitter.bnez(T5, "ts_int_entry")
          emitter.nop
          emitter.lui(T4, 0x01C0)
          emitter.sltu(T5, A0, T4)
          emitter.beqz(T5, "ts_int_entry")
          emitter.nop
          emitter.lw(T4, -8, A0)
          emitter.andi(T4, T4, 0xFFFF)
          emitter.ori(T5, ZERO, 0xF005)
          emitter.bne(T4, T5, "ts_int_entry")
          emitter.nop
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop

          # Hint 3: Nil -> ""
          emitter.label("ts_chk_nil")
          emitter.ori(T3, ZERO, 3)
          emitter.bne(A1, T3, "ts_chk_bool")
          emitter.nop
          emitter.sb(ZERO, 0, T0)
          emitter.move(T3, T0)
          emitter.jump("ts_done")
          emitter.nop

          # Hint 2: Bool -> "true" / "false"
          emitter.label("ts_chk_bool")
          emitter.ori(T3, ZERO, 2)
          emitter.bne(A1, T3, "ts_chk_float")
          emitter.nop
          emitter.beqz(A0, "ts_bool_false")
          emitter.nop
          emitter.ori(T3, ZERO, 0x74) # 't'
          emitter.sb(T3, 0, T0)
          emitter.ori(T3, ZERO, 0x72) # 'r'
          emitter.sb(T3, 1, T0)
          emitter.ori(T3, ZERO, 0x75) # 'u'
          emitter.sb(T3, 2, T0)
          emitter.ori(T3, ZERO, 0x65) # 'e'
          emitter.sb(T3, 3, T0)
          emitter.sb(ZERO, 4, T0)
          emitter.move(T3, T0)
          emitter.jump("ts_done")
          emitter.nop
          emitter.label("ts_bool_false")
          emitter.ori(T3, ZERO, 0x66) # 'f'
          emitter.sb(T3, 0, T0)
          emitter.ori(T3, ZERO, 0x61) # 'a'
          emitter.sb(T3, 1, T0)
          emitter.ori(T3, ZERO, 0x6C) # 'l'
          emitter.sb(T3, 2, T0)
          emitter.ori(T3, ZERO, 0x73) # 's'
          emitter.sb(T3, 3, T0)
          emitter.ori(T3, ZERO, 0x65) # 'e'
          emitter.sb(T3, 4, T0)
          emitter.sb(ZERO, 5, T0)
          emitter.move(T3, T0)
          emitter.jump("ts_done")
          emitter.nop

          # Hint 1: Float32 -> "[-]int.frac"
          emitter.label("ts_chk_float")
          emitter.ori(T3, ZERO, 1)
          emitter.bne(A1, T3, "ts_int_entry")
          emitter.nop
          emitter.move(T6, ZERO) # sign
          emitter.lui(T4, 0x7FFF)
          emitter.ori(T4, T4, 0xFFFF)
          emitter.and_(T5, A0, T4) # magnitude bits
          emitter.bnez(T5, "ts_flt_nz")
          emitter.nop
          emitter.ori(T3, ZERO, 0x30) # '0'
          emitter.sb(T3, 0, T0)
          emitter.ori(T3, ZERO, 0x2E) # '.'
          emitter.sb(T3, 1, T0)
          emitter.ori(T3, ZERO, 0x30) # '0'
          emitter.sb(T3, 2, T0)
          emitter.sb(ZERO, 3, T0)
          emitter.move(T3, T0)
          emitter.jump("ts_done")
          emitter.nop

          emitter.label("ts_flt_nz")
          emitter.bgez(A0, "ts_flt_pos")
          emitter.nop
          emitter.ori(T6, ZERO, 1)
          emitter.label("ts_flt_pos")
          emitter.mtc1(T5, F1) # |val|
          emitter.cvt_w_s(F2, F1)
          emitter.mfc1(T1, F2) # int_part
          emitter.cvt_s_w(F3, F2)
          emitter.sub_s(F4, F1, F3) # frac_part in [0.0, 1.0)
          emitter.lui(T4, 0x42C8)   # 100.0f
          emitter.mtc1(T4, F5)
          emitter.mul_s(F4, F4, F5)
          emitter.lui(T4, 0x3F00) # 0.5f rounding
          emitter.mtc1(T4, F5)
          emitter.add_s(F4, F4, F5)
          emitter.cvt_w_s(F4, F4)
          emitter.mfc1(T7, F4) # 0..100
          emitter.sltiu(T4, T7, 100)
          emitter.bnez(T4, "ts_flt_frac_ok")
          emitter.nop
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T7, T7, -100)
          emitter.label("ts_flt_frac_ok")
          # Write backwards from T0 + 23
          emitter.addiu(T3, T0, 23)
          emitter.sb(ZERO, 0, T3)
          emitter.ori(T4, ZERO, 10)
          emitter.divu(T7, T4)
          emitter.mflo(T8) # tenths
          emitter.mfhi(T9) # hundredths
          emitter.beqz(T9, "ts_flt_skip_d2")
          emitter.nop
          emitter.addiu(T9, T9, 0x30)
          emitter.addiu(T3, T3, -1)
          emitter.sb(T9, 0, T3)
          emitter.label("ts_flt_skip_d2")
          emitter.addiu(T8, T8, 0x30)
          emitter.addiu(T3, T3, -1)
          emitter.sb(T8, 0, T3)
          emitter.ori(T8, ZERO, 0x2E) # '.'
          emitter.addiu(T3, T3, -1)
          emitter.sb(T8, 0, T3)
          emitter.bnez(T1, "ts_loop")
          emitter.nop
          emitter.ori(T8, ZERO, 0x30) # '0'
          emitter.addiu(T3, T3, -1)
          emitter.sb(T8, 0, T3)
          emitter.jump("ts_digits_done")

          # Hint 0: Signed Int32
          emitter.label("ts_int_entry")
          emitter.move(T1, A0)
          emitter.bnez(T1, "ts_non_zero")
          emitter.nop
          emitter.ori(T2, ZERO, 0x30) # '0'
          emitter.sb(T2, 0, T0)
          emitter.sb(ZERO, 1, T0)
          emitter.move(T3, T0)
          emitter.jump("ts_done")
          emitter.nop

          emitter.label("ts_non_zero")
          emitter.move(T6, ZERO) # sign flag (0 = positive, 1 = negative)
          emitter.bgez(T1, "ts_abs_done")
          emitter.nop
          emitter.ori(T6, ZERO, 1)
          emitter.subu(T1, ZERO, T1)
          emitter.label("ts_abs_done")

          emitter.addiu(T3, T0, 23)
          emitter.sb(ZERO, 0, T3)
          emitter.ori(T4, ZERO, 10)
          emitter.label("ts_loop")
          emitter.beqz(T1, "ts_digits_done")
          emitter.nop
          emitter.divu(T1, T4)
          emitter.mflo(T1)
          emitter.mfhi(T5)
          emitter.addiu(T5, T5, 0x30)
          emitter.addiu(T3, T3, -1)
          emitter.sb(T5, 0, T3)
          emitter.jump("ts_loop")
          emitter.nop

          emitter.label("ts_digits_done")
          emitter.beqz(T6, "ts_done")
          emitter.nop
          emitter.ori(T5, ZERO, 0x2D) # '-'
          emitter.addiu(T3, T3, -1)
          emitter.sb(T5, 0, T3)

          # Copy formatted SPRAM buffer T3 out to a persistent GC Heap Atomic String!
          emitter.label("ts_done")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.move(S0, T3)
          emitter.move(T1, S0)
          emitter.move(T2, ZERO)
          emitter.label("ts_len_loop")
          emitter.lbu(T4, 0, T1)
          emitter.beqz(T4, "ts_len_done")
          emitter.nop
          emitter.addiu(T2, T2, 1)
          emitter.addiu(T1, T1, 1)
          emitter.jump("ts_len_loop")
          emitter.nop
          emitter.label("ts_len_done")
          emitter.addiu(A0, T2, 1)
          emitter.call("Citrine_StringAlloc")
          emitter.move(T1, S0)
          emitter.move(T2, V0)
          emitter.label("ts_cpy_loop")
          emitter.lbu(T4, 0, T1)
          emitter.sb(T4, 0, T2)
          emitter.beqz(T4, "ts_cpy_done")
          emitter.nop
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T2, T2, 1)
          emitter.jump("ts_cpy_loop")
          emitter.nop
          emitter.label("ts_cpy_done")
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_StringSplit" # A0 = str, A1 = delim -> V0 = Array(String)
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # cur_str
          emitter.sw(S1, 36, SP) # delim
          emitter.sw(S2, 32, SP) # result_arr
          emitter.sw(S3, 28, SP) # delim_len
          emitter.sw(S4, 24, SP) # seg_end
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

          # Measure delim_len in S3 (default 1 space if S1 < 0x00100000)
          emitter.move(S3, ZERO)
          emitter.sltu(T1, S1, T0)
          emitter.bnez(T1, "split_ret")
          emitter.nop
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
          emitter.lw(S4, 24, SP)
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_RegexNew"
          # A0 = pattern_str -> V0 = Regex heap object (0xF021, 16B: 0=pattern_str, 4=nfa_buf_ptr, 8=num_states)
          # Compiles pattern_str once into a 256-state max Thompson NFA (8 bytes/state: [op:u16, out1:u16, aux:u32]).
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP) # pattern_str
          emitter.sw(S1, 20, SP) # rx_obj
          emitter.move(S0, A0)
          emitter.ori(A0, ZERO, 16)
          emitter.call("Citrine_PointerMalloc")
          emitter.move(S1, V0)
          emitter.ori(T0, ZERO, 0xF021)
          emitter.sw(T0, -8, S1)
          emitter.sw(S0, 0, S1)
          emitter.li(A0, 2048) # 256 states * 8 bytes
          emitter.call("Citrine_PointerMallocAtomic")
          emitter.sw(V0, 4, S1)
          emitter.move(A0, S0)
          emitter.move(A1, V0)
          emitter.call("Citrine_RegexCompileNFA")
          emitter.sw(V0, 8, S1) # num_states
          emitter.move(V0, S1)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_RegexMatch" # (A0, A1) = (str, rx) or (rx, str) -> V0 = match index (>= 0) or -1
          # Iterative Linear-Time O(n * m) Thompson NFA / Pike VM (zero recursion, supports (...) | * + ? ^ $ . [...] \d \w \s)
          # Stack Workspace (2,368 bytes):
          #   0..15(SP):     call scratch
          #   16..527(SP):   clist (256 * u16)
          #   528..1039(SP): nlist (256 * u16)
          #   1040..1551(SP):visited (256 * u16 generation tags)
          #   1552..2063(SP):eps_stack (256 * u16 iterative epsilon-closure stack)
          #   2064..2319(SP):unused/margin
          #   2320..2364(SP):saved S0..S7, RA
          emitter.addiu(SP, SP, -2368)
          emitter.sw(RA, 2364, SP)
          emitter.sw(S0, 2360, SP) # text_base
          emitter.sw(S1, 2356, SP) # nfa_base
          emitter.sw(S2, 2352, SP) # start_idx
          emitter.sw(S3, 2348, SP) # cur_pos
          emitter.sw(S4, 2344, SP) # clist_ptr
          emitter.sw(S5, 2340, SP) # nlist_ptr
          emitter.sw(S6, 2336, SP) # clist_len
          emitter.sw(S7, 2332, SP) # gen_id

          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "rx_fail_ret")
          emitter.nop
          emitter.sltu(T1, A1, T0)
          emitter.bnez(T1, "rx_fail_ret")
          emitter.nop

          # Detect which of A0 / A1 is the Regex heap object (-8(ptr) & 0xFFFF == 0xF021)
          emitter.andi(T1, A1, 0xF)
          emitter.bnez(T1, "rx_chk_a0_obj")
          emitter.nop
          emitter.lui(T1, 0x00A0)
          emitter.sltu(T1, A1, T1)
          emitter.bnez(T1, "rx_chk_a0_obj")
          emitter.nop
          emitter.lw(T2, -8, A1)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.ori(T3, ZERO, 0xF021)
          emitter.bne(T2, T3, "rx_chk_a0_obj")
          emitter.nop
          emitter.move(S0, A0)
          emitter.lw(S1, 4, A1) # nfa_base
          emitter.bnez(S1, "rx_have_nfa")
          emitter.nop
          emitter.lw(A0, 0, A1)
          emitter.jump("rx_build_raw_nfa")
          emitter.nop

          emitter.label("rx_chk_a0_obj")
          emitter.andi(T1, A0, 0xF)
          emitter.bnez(T1, "rx_raw_pair")
          emitter.nop
          emitter.lui(T1, 0x00A0)
          emitter.sltu(T1, A0, T1)
          emitter.bnez(T1, "rx_raw_pair")
          emitter.nop
          emitter.lw(T2, -8, A0)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.ori(T3, ZERO, 0xF021)
          emitter.bne(T2, T3, "rx_raw_pair")
          emitter.nop
          emitter.move(S0, A1)
          emitter.lw(S1, 4, A0)
          emitter.bnez(S1, "rx_have_nfa")
          emitter.nop
          emitter.lw(A0, 0, A0)
          emitter.jump("rx_build_raw_nfa")
          emitter.nop

          emitter.label("rx_raw_pair")
          emitter.move(S0, A0)
          emitter.move(A0, A1)
          emitter.label("rx_build_raw_nfa")
          emitter.call("Citrine_RegexNew")
          emitter.lw(S1, 4, V0)

          emitter.label("rx_have_nfa")
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, S0, T0)
          emitter.bnez(T1, "rx_fail_ret")
          emitter.nop
          emitter.sltu(T1, S1, T0)
          emitter.bnez(T1, "rx_fail_ret")
          emitter.nop

          # Zero visited[0..255] (512 bytes = 32 quadwords at SP + 1040)
          emitter.addiu(T0, SP, 1040)
          emitter.addiu(T1, SP, 1552)
          emitter.label("rx_clr_vis")
          emitter.sq(ZERO, 0, T0)
          emitter.addiu(T0, T0, 16)
          emitter.bne(T0, T1, "rx_clr_vis")
          emitter.nop
          emitter.move(S7, ZERO) # gen_id = 0
          emitter.move(S2, ZERO) # start_idx = 0

          # Outer search loop over candidate match start indices 0..strlen(text)
          emitter.label("rx_start_loop")
          emitter.addiu(S4, SP, 16)  # clist
          emitter.addiu(S5, SP, 528) # nlist
          emitter.move(S3, S2)       # cur_pos = start_idx

          # Bump gen_id (reset visited if wrapping 0x7FFF)
          emitter.addiu(S7, S7, 1)
          emitter.sltiu(T0, S7, 0x7FFF)
          emitter.bnez(T0, "rx_gen_ok1")
          emitter.nop
          emitter.addiu(T0, SP, 1040)
          emitter.addiu(T1, SP, 1552)
          emitter.label("rx_clr_vis_w1")
          emitter.sq(ZERO, 0, T0)
          emitter.addiu(T0, T0, 16)
          emitter.bne(T0, T1, "rx_clr_vis_w1")
          emitter.nop
          emitter.ori(S7, ZERO, 1)
          emitter.label("rx_gen_ok1")

          # Seed clist with epsilon-closure of state 0 at cur_pos = start_idx
          emitter.move(A0, ZERO) # root state = 0
          emitter.move(A1, S4)   # target_list = clist
          emitter.move(A2, ZERO) # current_len = 0
          emitter.call("Citrine_RegexAddState")
          emitter.bltz(V0, "rx_matched_ret") # < 0 means OP_MATCH reached!
          emitter.nop
          emitter.move(S6, V0) # clist_len

          # Step character-by-character from cur_pos while clist_len > 0
          emitter.label("rx_step_loop")
          emitter.blez(S6, "rx_advance_start")
          emitter.nop
          emitter.addu(T0, S0, S3)
          emitter.lbu(T1, 0, T0) # ch = text[cur_pos]
          emitter.beqz(T1, "rx_advance_start")
          emitter.nop
          emitter.sw(T1, 0, SP)  # save ch at 0(SP)
          emitter.sw(ZERO, 4, SP) # nlist_len = 0 at 4(SP)
          emitter.sw(ZERO, 8, SP) # i = 0 at 8(SP)

          # Bump gen_id for nlist deduplication
          emitter.addiu(S7, S7, 1)
          emitter.sltiu(T0, S7, 0x7FFF)
          emitter.bnez(T0, "rx_gen_ok2")
          emitter.nop
          emitter.addiu(T0, SP, 1040)
          emitter.addiu(T1, SP, 1552)
          emitter.label("rx_clr_vis_w2")
          emitter.sq(ZERO, 0, T0)
          emitter.addiu(T0, T0, 16)
          emitter.bne(T0, T1, "rx_clr_vis_w2")
          emitter.nop
          emitter.ori(S7, ZERO, 1)
          emitter.label("rx_gen_ok2")

          emitter.addiu(S3, S3, 1) # cur_pos += 1 (for OP_BOL/OP_EOL inside nlist closure!)

          emitter.label("rx_clist_loop")
          emitter.lw(T0, 8, SP) # i
          emitter.sltu(T1, T0, S6)
          emitter.beqz(T1, "rx_clist_done")
          emitter.nop
          emitter.addiu(T2, T0, 1)
          emitter.sw(T2, 8, SP)
          emitter.sll(T2, T0, 1)
          emitter.addu(T2, S4, T2)
          emitter.lhu(T3, 0, T2) # st_idx
          emitter.sll(T4, T3, 3)
          emitter.addu(T4, S1, T4) # st_ptr
          emitter.lhu(T5, 2, T4)   # out1
          emitter.sw(T5, 12, SP)
          emitter.lw(A0, 4, T4)    # atom_ptr
          emitter.lw(A1, 0, SP)    # ch
          emitter.call("Citrine_RegexAtomMatch")
          emitter.beqz(V0, "rx_clist_loop")
          emitter.nop
          emitter.lw(A0, 12, SP) # out1
          emitter.move(A1, S5)   # nlist
          emitter.lw(A2, 4, SP)  # nlist_len
          emitter.call("Citrine_RegexAddState")
          emitter.bltz(V0, "rx_matched_ret")
          emitter.nop
          emitter.sw(V0, 4, SP)
          emitter.jump("rx_clist_loop")
          emitter.nop

          emitter.label("rx_clist_done")
          # Swap clist (S4) and nlist (S5)
          emitter.move(T0, S4)
          emitter.move(S4, S5)
          emitter.move(S5, T0)
          emitter.lw(S6, 4, SP) # clist_len = nlist_len
          emitter.jump("rx_step_loop")
          emitter.nop

          emitter.label("rx_advance_start")
          emitter.addu(T0, S0, S2)
          emitter.lbu(T1, 0, T0)
          emitter.beqz(T1, "rx_fail_ret")
          emitter.nop
          emitter.addiu(S2, S2, 1)
          emitter.jump("rx_start_loop")
          emitter.nop

          emitter.label("rx_matched_ret")
          emitter.move(V0, S2)
          emitter.jump("rx_cleanup")
          emitter.nop

          emitter.label("rx_fail_ret")
          emitter.lui(V0, 0x8000) # NIL_INT32_SENTINEL (Int32::MIN < 0, so >= 0 and Int32? nil? both work!)

          emitter.label("rx_cleanup")
          emitter.lw(S7, 2332, SP)
          emitter.lw(S6, 2336, SP)
          emitter.lw(S5, 2340, SP)
          emitter.lw(S4, 2344, SP)
          emitter.lw(S3, 2348, SP)
          emitter.lw(S2, 2352, SP)
          emitter.lw(S1, 2356, SP)
          emitter.lw(S0, 2360, SP)
          emitter.lw(RA, 2364, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 2368)

          # --- Internal Iterative Epsilon-Closure Helper: Citrine_RegexAddState ---
          # Inputs: A0 = initial_state, A1 = list_ptr, A2 = list_len
          # Uses live caller context: S0 = text_base, S1 = nfa_base, S3 = cur_pos, S7 = gen_id,
          #   SP+1040 = visited[256], SP+1552 = eps_stack[256]
          # Returns: V0 = updated list_len, OR -1 if OP_MATCH (0) is reached!
          emitter.label("Citrine_RegexAddState")
          emitter.addiu(T8, SP, 1552) # eps_base
          emitter.sh(A0, 0, T8)
          emitter.ori(T9, ZERO, 1)    # eps_sp = 1
          emitter.move(V0, A2)        # list_len

          emitter.label("rxas_loop")
          emitter.blez(T9, "rxas_done")
          emitter.nop
          emitter.addiu(T9, T9, -1)
          emitter.sll(T0, T9, 1)
          emitter.addu(T0, T8, T0)
          emitter.lhu(T1, 0, T0) # st_idx
          emitter.sltiu(T2, T1, 256)
          emitter.beqz(T2, "rxas_loop")
          emitter.nop

          # Deduplicate against visited[st_idx] == S7 (gen_id)
          emitter.addiu(T2, SP, 1040)
          emitter.sll(T3, T1, 1)
          emitter.addu(T2, T2, T3)
          emitter.lhu(T4, 0, T2)
          emitter.beq(T4, S7, "rxas_loop")
          emitter.nop
          emitter.sh(S7, 0, T2)

          emitter.sll(T3, T1, 3)
          emitter.addu(T3, S1, T3) # st_ptr
          emitter.lhu(T4, 0, T3)   # op
          emitter.beqz(T4, "rxas_hit_match") # 0 = OP_MATCH!
          emitter.nop
          emitter.lhu(T5, 2, T3) # out1

          # 5 = OP_JMP
          emitter.ori(T6, ZERO, 5)
          emitter.beq(T4, T6, "rxas_push_out1")
          # 1 = OP_SPLIT
          emitter.ori(T6, ZERO, 1)
          emitter.beq(T4, T6, "rxas_split")
          # 3 = OP_BOL ('^')
          emitter.ori(T6, ZERO, 3)
          emitter.beq(T4, T6, "rxas_bol")
          # 4 = OP_EOL ('$')
          emitter.ori(T6, ZERO, 4)
          emitter.beq(T4, T6, "rxas_eol")
          emitter.nop

          # 2 = OP_ATOM: append st_idx to target_list (A1)
          emitter.sltiu(T6, V0, 256)
          emitter.beqz(T6, "rxas_loop")
          emitter.nop
          emitter.sll(T6, V0, 1)
          emitter.addu(T6, A1, T6)
          emitter.sh(T1, 0, T6)
          emitter.addiu(V0, V0, 1)
          emitter.jump("rxas_loop")
          emitter.nop

          emitter.label("rxas_bol")
          emitter.bnez(S3, "rxas_loop")
          emitter.nop
          emitter.jump("rxas_push_out1")
          emitter.nop

          emitter.label("rxas_eol")
          emitter.addu(T6, S0, S3)
          emitter.lbu(T7, 0, T6)
          emitter.bnez(T7, "rxas_loop")
          emitter.nop
          emitter.jump("rxas_push_out1")
          emitter.nop

          emitter.label("rxas_split")
          emitter.lw(T6, 4, T3) # out2
          emitter.sltiu(T7, T9, 255)
          emitter.beqz(T7, "rxas_push_out1")
          emitter.nop
          emitter.sll(T7, T9, 1)
          emitter.addu(T7, T8, T7)
          emitter.sh(T6, 0, T7)
          emitter.addiu(T9, T9, 1)

          emitter.label("rxas_push_out1")
          emitter.sltiu(T7, T9, 256)
          emitter.beqz(T7, "rxas_loop")
          emitter.nop
          emitter.sll(T7, T9, 1)
          emitter.addu(T7, T8, T7)
          emitter.sh(T5, 0, T7)
          emitter.addiu(T9, T9, 1)
          emitter.jump("rxas_loop")
          emitter.nop

          emitter.label("rxas_hit_match")
          emitter.li(V0, -1)
          emitter.label("rxas_done")
          emitter.jr(RA)
          emitter.nop

          # --- Single-Pass Thompson NFA Compiler: Citrine_RegexCompileNFA(A0 = pat_str, A1 = nfa_buf) -> V0 = num_states ---
          # State layout (8B): [0: op u16, 2: out1 u16, 4: aux_or_out2 u32]
          # Ops: 0=MATCH, 1=SPLIT, 2=ATOM, 3=BOL, 4=EOL, 5=JMP
          # Stack frame (160B): 0..127(SP) = 16 x 8B paren stack [grp_hdr:u16, alt_hdr:u16, end_head:u16, pad:u16]
          emitter.label("Citrine_RegexCompileNFA")
          emitter.addiu(SP, SP, -160)
          emitter.sw(RA, 156, SP)
          emitter.sw(S0, 152, SP) # pat_ptr
          emitter.sw(S1, 148, SP) # nfa_buf
          emitter.sw(S2, 144, SP) # cur_n (state count, max 254)
          emitter.sw(S3, 140, SP) # last_start (0xFFFF if none)
          emitter.sw(S4, 136, SP) # grp_hdr
          emitter.sw(S5, 132, SP) # alt_hdr
          emitter.sw(S6, 128, SP) # end_jmp_head
          emitter.sw(S7, 124, SP) # paren_depth (max 15)

          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.move(S2, ZERO)
          emitter.ori(S3, ZERO, 0xFFFF)
          emitter.move(S7, ZERO)

          # Open top-level group: s0 = JMP->1 (grp_hdr), s1 = JMP->2 (alt_hdr)
          emitter.ori(T0, ZERO, 5)
          emitter.ori(T1, ZERO, 1)
          emitter.sh(T0, 0, S1); emitter.sh(T1, 2, S1); emitter.sw(ZERO, 4, S1)
          emitter.ori(T1, ZERO, 2)
          emitter.sh(T0, 8, S1); emitter.sh(T1, 10, S1); emitter.sw(ZERO, 12, S1)
          emitter.move(S4, ZERO)
          emitter.ori(S5, ZERO, 1)
          emitter.ori(S6, ZERO, 0xFFFF)
          emitter.ori(S2, ZERO, 2)

          emitter.label("rxc_loop")
          emitter.sltiu(T0, S2, 250)
          emitter.beqz(T0, "rxc_finish")
          emitter.nop
          emitter.lbu(T0, 0, S0)
          emitter.beqz(T0, "rxc_finish")
          emitter.nop

          # Quantifiers '*', '+', '?', '{n}', '{n,}', '{n,m}' operating on [S3 .. S2) when S3 != 0xFFFF
          emitter.ori(T1, ZERO, 0xFFFF)
          emitter.beq(S3, T1, "rxc_not_quant")
          emitter.nop
          emitter.ori(T1, ZERO, 0x3F) # '?'
          emitter.beq(T0, T1, "rxc_q_opt")
          emitter.ori(T1, ZERO, 0x2B) # '+'
          emitter.beq(T0, T1, "rxc_q_plus")
          emitter.ori(T1, ZERO, 0x2A) # '*'
          emitter.beq(T0, T1, "rxc_q_star")
          emitter.ori(T1, ZERO, 0x7B) # '{'
          emitter.beq(T0, T1, "rxc_q_brace")
          emitter.nop
          emitter.jump("rxc_not_quant")
          emitter.nop

          emitter.label("rxc_q_opt")
          # Overwrite S3 to OP_SPLIT(out1 = S3 + 1, out2 = S2)
          emitter.sll(T2, S3, 3); emitter.addu(T2, S1, T2)
          emitter.ori(T3, ZERO, 1); emitter.sh(T3, 0, T2)
          emitter.addiu(T3, S3, 1); emitter.sh(T3, 2, T2)
          emitter.sw(S2, 4, T2)
          emitter.ori(S3, ZERO, 0xFFFF)
          emitter.addiu(S0, S0, 1)
          emitter.jump("rxc_loop")
          emitter.nop

          emitter.label("rxc_q_plus")
          # Append s = OP_SPLIT(out1 = S3 + 1, out2 = S2 + 1)
          emitter.sll(T2, S2, 3); emitter.addu(T2, S1, T2)
          emitter.ori(T3, ZERO, 1); emitter.sh(T3, 0, T2)
          emitter.addiu(T3, S3, 1); emitter.sh(T3, 2, T2)
          emitter.addiu(T4, S2, 1); emitter.sw(T4, 4, T2)
          emitter.move(S2, T4)
          emitter.ori(S3, ZERO, 0xFFFF)
          emitter.addiu(S0, S0, 1)
          emitter.jump("rxc_loop")
          emitter.nop

          emitter.label("rxc_q_star")
          emitter.addiu(S0, S0, 1)
          emitter.label("rxc_q_star_apply")
          # Append s = OP_JMP(out1 = S3), overwrite S3 to OP_SPLIT(out1 = S3 + 1, out2 = S2 + 1)
          emitter.sll(T2, S2, 3); emitter.addu(T2, S1, T2)
          emitter.ori(T3, ZERO, 5); emitter.sh(T3, 0, T2)
          emitter.sh(S3, 2, T2); emitter.sw(ZERO, 4, T2)
          emitter.addiu(S2, S2, 1)
          emitter.sll(T2, S3, 3); emitter.addu(T2, S1, T2)
          emitter.ori(T3, ZERO, 1); emitter.sh(T3, 0, T2)
          emitter.addiu(T3, S3, 1); emitter.sh(T3, 2, T2)
          emitter.sw(S2, 4, T2)
          emitter.ori(S3, ZERO, 0xFFFF)
          emitter.jump("rxc_loop")
          emitter.nop

          # Bounded repetition quantifier: {n}, {n,}, {n,m}
          emitter.label("rxc_q_brace")
          emitter.addiu(T2, S0, 1) # cursor after '{'
          emitter.move(T6, ZERO)   # min_n = 0
          emitter.move(T4, ZERO)   # digit_count = 0
          emitter.ori(T5, ZERO, 10)
          emitter.label("rxc_qb_min_loop")
          emitter.lbu(T3, 0, T2)
          emitter.addiu(T1, T3, -0x30)
          emitter.sltiu(V0, T1, 10)
          emitter.beqz(V0, "rxc_qb_min_done")
          emitter.nop
          emitter.mult(T6, T5)
          emitter.mflo(T6)
          emitter.addu(T6, T6, T1)
          emitter.addiu(T4, T4, 1)
          emitter.addiu(T2, T2, 1)
          emitter.jump("rxc_qb_min_loop")
          emitter.nop

          emitter.label("rxc_qb_min_done")
          emitter.beqz(T4, "rxc_qb_abort")
          emitter.nop
          emitter.ori(T1, ZERO, 0x7D) # '}' -> exact {n}
          emitter.bne(T3, T1, "rxc_qb_chk_comma")
          emitter.nop
          emitter.move(T7, T6)        # max_m = min_n
          emitter.move(T8, ZERO)      # unbounded = 0
          emitter.addiu(T9, T2, 1)    # next_pat
          emitter.jump("rxc_qb_parsed")
          emitter.nop

          emitter.label("rxc_qb_chk_comma")
          emitter.ori(T1, ZERO, 0x2C) # ','
          emitter.bne(T3, T1, "rxc_qb_abort")
          emitter.nop
          emitter.addiu(T2, T2, 1)
          emitter.lbu(T3, 0, T2)
          emitter.ori(T1, ZERO, 0x7D) # '}' -> {n,}
          emitter.bne(T3, T1, "rxc_qb_max_parse")
          emitter.nop
          emitter.move(T7, T6)
          emitter.ori(T8, ZERO, 1)    # unbounded = 1
          emitter.addiu(T9, T2, 1)
          emitter.jump("rxc_qb_parsed")
          emitter.nop

          emitter.label("rxc_qb_max_parse")
          emitter.move(T7, ZERO)
          emitter.move(T4, ZERO)
          emitter.label("rxc_qb_max_loop")
          emitter.lbu(T3, 0, T2)
          emitter.addiu(T1, T3, -0x30)
          emitter.sltiu(V0, T1, 10)
          emitter.beqz(V0, "rxc_qb_max_done")
          emitter.nop
          emitter.mult(T7, T5)
          emitter.mflo(T7)
          emitter.addu(T7, T7, T1)
          emitter.addiu(T4, T4, 1)
          emitter.addiu(T2, T2, 1)
          emitter.jump("rxc_qb_max_loop")
          emitter.nop

          emitter.label("rxc_qb_max_done")
          emitter.beqz(T4, "rxc_qb_abort")
          emitter.ori(T1, ZERO, 0x7D)
          emitter.bne(T3, T1, "rxc_qb_abort")
          emitter.nop
          emitter.slt(T1, T7, T6) # max_m < min_n?
          emitter.bnez(T1, "rxc_qb_abort")
          emitter.nop
          emitter.move(T8, ZERO)
          emitter.addiu(T9, T2, 1)
          emitter.jump("rxc_qb_parsed")
          emitter.nop

          emitter.label("rxc_qb_abort")
          emitter.lbu(T0, 0, S0)
          emitter.jump("rxc_not_quant")
          emitter.nop

          # Execute valid {T6=min_n, T7=max_m, T8=unbounded}, advancing S0 = T9
          emitter.label("rxc_qb_parsed")
          emitter.move(S0, T9)
          emitter.subu(A0, S2, S3) # A0 = K (template block state count)
          emitter.blez(A0, "rxc_qb_finish")
          emitter.nop

          emitter.bnez(T6, "rxc_qb_min_pos")
          emitter.nop
          # min_n == 0:
          emitter.bnez(T8, "rxc_q_star_apply") # {0,} == *
          emitter.nop
          emitter.bnez(T7, "rxc_qb_zero_to_m")
          emitter.nop
          # {0}: collapse [S3..S2) to 1-state epsilon JMP S3 -> S3+1
          emitter.sll(T2, S3, 3); emitter.addu(T2, S1, T2)
          emitter.ori(T3, ZERO, 5); emitter.sh(T3, 0, T2)
          emitter.addiu(T3, S3, 1); emitter.sh(T3, 2, T2)
          emitter.sw(ZERO, 4, T2)
          emitter.move(S2, T3)
          emitter.jump("rxc_qb_finish")
          emitter.nop

          emitter.label("rxc_qb_zero_to_m")
          # {0, m} (m >= 1): turn copy #1 [S3..S2) into OP_SPLIT(S3+1, S2), then clone (m - 1) optional copies
          emitter.sll(T2, S3, 3); emitter.addu(T2, S1, T2)
          emitter.ori(T3, ZERO, 1); emitter.sh(T3, 0, T2)
          emitter.addiu(T3, S3, 1); emitter.sh(T3, 2, T2)
          emitter.sw(S2, 4, T2)
          emitter.addiu(A1, T7, -1) # remaining clones (already optional because S3 is OP_SPLIT!)
          emitter.move(A2, ZERO)    # mark_optional_each = 0 (template is already optional)
          emitter.move(A3, S3)      # last_copy_start
          emitter.jump("rxc_qb_clone_copies")
          emitter.nop

          emitter.label("rxc_qb_min_pos")
          # min_n >= 1: emit (min_n - 1) mandatory clones first, tracking last_copy_start in A3
          emitter.addiu(A1, T6, -1)
          emitter.move(A3, S3)
          emitter.label("rxc_qb_mand_loop")
          emitter.blez(A1, "rxc_qb_after_mand")
          emitter.nop
          emitter.addu(T1, S2, A0)
          emitter.sltiu(T1, T1, 249)
          emitter.beqz(T1, "rxc_qb_finish")
          emitter.nop
          emitter.move(A3, S2)      # last_copy_start = dst_base
          emitter.subu(V1, S2, S3)  # delta = dst_base - orig_S3
          emitter.move(T0, ZERO)    # idx = 0
          emitter.label("rxc_qb_mand_cp")
          emitter.slt(T1, T0, A0)
          emitter.beqz(T1, "rxc_qb_mand_cp_done")
          emitter.nop
          emitter.addu(T2, S3, T0); emitter.sll(T2, T2, 3); emitter.addu(T2, S1, T2)
          emitter.addu(T3, S2, T0); emitter.sll(T3, T3, 3); emitter.addu(T3, S1, T3)
          emitter.lhu(T4, 0, T2) # op
          emitter.lhu(T5, 2, T2) # out1
          emitter.lw(V0, 4, T2)  # aux_or_out2
          emitter.ori(T1, ZERO, 0xFFFF)
          emitter.beq(T5, T1, "rxc_qb_m_no_o1")
          emitter.nop
          emitter.addu(T5, T5, V1)
          emitter.label("rxc_qb_m_no_o1")
          emitter.ori(T1, ZERO, 1)
          emitter.bne(T4, T1, "rxc_qb_m_no_o2")
          emitter.nop
          emitter.addu(V0, V0, V1)
          emitter.label("rxc_qb_m_no_o2")
          emitter.sh(T4, 0, T3); emitter.sh(T5, 2, T3); emitter.sw(V0, 4, T3)
          emitter.addiu(T0, T0, 1)
          emitter.jump("rxc_qb_mand_cp")
          emitter.nop
          emitter.label("rxc_qb_mand_cp_done")
          emitter.addu(S2, S2, A0)
          emitter.addiu(A1, A1, -1)
          emitter.jump("rxc_qb_mand_loop")
          emitter.nop

          emitter.label("rxc_qb_after_mand")
          emitter.beqz(T8, "rxc_qb_bounded_tail")
          emitter.nop
          # {min_n,} with min_n >= 1: apply '+' to last_copy_start (A3)
          emitter.sltiu(T1, S2, 249)
          emitter.beqz(T1, "rxc_qb_finish")
          emitter.nop
          emitter.sll(T2, S2, 3); emitter.addu(T2, S1, T2)
          emitter.ori(T3, ZERO, 1); emitter.sh(T3, 0, T2)
          emitter.addiu(T3, A3, 1); emitter.sh(T3, 2, T2)
          emitter.addiu(T4, S2, 1); emitter.sw(T4, 4, T2)
          emitter.move(S2, T4)
          emitter.jump("rxc_qb_finish")
          emitter.nop

          emitter.label("rxc_qb_bounded_tail")
          emitter.subu(A1, T7, T6) # optional clones = max_m - min_n
          emitter.ori(A2, ZERO, 1) # overwrite each clone's header to OP_SPLIT!

          emitter.label("rxc_qb_clone_copies")
          emitter.blez(A1, "rxc_qb_finish")
          emitter.nop
          emitter.addu(T1, S2, A0)
          emitter.sltiu(T1, T1, 249)
          emitter.beqz(T1, "rxc_qb_finish")
          emitter.nop
          emitter.move(A3, S2)     # opt_base = S2
          emitter.subu(V1, S2, S3) # delta = opt_base - orig_S3
          emitter.move(T0, ZERO)
          emitter.label("rxc_qb_opt_cp")
          emitter.slt(T1, T0, A0)
          emitter.beqz(T1, "rxc_qb_opt_cp_done")
          emitter.nop
          emitter.addu(T2, S3, T0); emitter.sll(T2, T2, 3); emitter.addu(T2, S1, T2)
          emitter.addu(T3, S2, T0); emitter.sll(T3, T3, 3); emitter.addu(T3, S1, T3)
          emitter.lhu(T4, 0, T2)
          emitter.lhu(T5, 2, T2)
          emitter.lw(V0, 4, T2)
          emitter.ori(T1, ZERO, 0xFFFF)
          emitter.beq(T5, T1, "rxc_qb_o_no_o1")
          emitter.nop
          emitter.addu(T5, T5, V1)
          emitter.label("rxc_qb_o_no_o1")
          emitter.ori(T1, ZERO, 1)
          emitter.bne(T4, T1, "rxc_qb_o_no_o2")
          emitter.nop
          emitter.addu(V0, V0, V1)
          emitter.label("rxc_qb_o_no_o2")
          emitter.sh(T4, 0, T3); emitter.sh(T5, 2, T3); emitter.sw(V0, 4, T3)
          emitter.addiu(T0, T0, 1)
          emitter.jump("rxc_qb_opt_cp")
          emitter.nop
          emitter.label("rxc_qb_opt_cp_done")
          emitter.addu(S2, S2, A0)
          emitter.beqz(A2, "rxc_qb_opt_next")
          emitter.nop
          # Overwrite opt_base (A3) header to OP_SPLIT(opt_base + 1, S2)
          emitter.sll(T2, A3, 3); emitter.addu(T2, S1, T2)
          emitter.ori(T3, ZERO, 1); emitter.sh(T3, 0, T2)
          emitter.addiu(T3, A3, 1); emitter.sh(T3, 2, T2)
          emitter.sw(S2, 4, T2)
          emitter.label("rxc_qb_opt_next")
          emitter.addiu(A1, A1, -1)
          emitter.jump("rxc_qb_clone_copies")
          emitter.nop

          emitter.label("rxc_qb_finish")
          emitter.ori(S3, ZERO, 0xFFFF)
          emitter.jump("rxc_loop")
          emitter.nop

          emitter.label("rxc_not_quant")
          # '(' open group
          emitter.ori(T1, ZERO, 0x28)
          emitter.bne(T0, T1, "rxc_chk_close")
          emitter.nop
          emitter.sltiu(T2, S7, 15)
          emitter.beqz(T2, "rxc_skip_ch")
          emitter.nop
          emitter.sll(T2, S7, 3); emitter.addu(T2, SP, T2)
          emitter.sh(S4, 0, T2); emitter.sh(S5, 2, T2); emitter.sh(S6, 4, T2)
          emitter.addiu(S7, S7, 1)
          emitter.move(S4, S2)
          emitter.sll(T2, S2, 3); emitter.addu(T2, S1, T2)
          emitter.ori(T3, ZERO, 5); emitter.addiu(T4, S2, 1)
          emitter.sh(T3, 0, T2); emitter.sh(T4, 2, T2); emitter.sw(ZERO, 4, T2)
          emitter.move(S5, T4)
          emitter.addiu(T5, S2, 2)
          emitter.sh(T3, 8, T2); emitter.sh(T5, 10, T2); emitter.sw(ZERO, 12, T2)
          emitter.move(S2, T5)
          emitter.ori(S6, ZERO, 0xFFFF)
          emitter.ori(S3, ZERO, 0xFFFF)
          emitter.addiu(S0, S0, 1)
          emitter.jump("rxc_loop")
          emitter.nop

          emitter.label("rxc_chk_close")
          # ')' close group
          emitter.ori(T1, ZERO, 0x29)
          emitter.bne(T0, T1, "rxc_chk_pipe")
          emitter.nop
          emitter.blez(S7, "rxc_skip_ch")
          emitter.nop
          # Patch end_jmp_head chain -> S2
          emitter.label("rxc_patch_grp")
          emitter.ori(T2, ZERO, 0xFFFF)
          emitter.beq(S6, T2, "rxc_pop_grp")
          emitter.nop
          emitter.sll(T3, S6, 3); emitter.addu(T3, S1, T3)
          emitter.lhu(T4, 2, T3)
          emitter.sh(S2, 2, T3)
          emitter.move(S6, T4)
          emitter.jump("rxc_patch_grp")
          emitter.nop
          emitter.label("rxc_pop_grp")
          emitter.move(S3, S4) # last_start = closed group's grp_hdr!
          emitter.addiu(S7, S7, -1)
          emitter.sll(T2, S7, 3); emitter.addu(T2, SP, T2)
          emitter.lhu(S4, 0, T2); emitter.lhu(S5, 2, T2); emitter.lhu(S6, 4, T2)
          emitter.addiu(S0, S0, 1)
          emitter.jump("rxc_loop")
          emitter.nop

          emitter.label("rxc_chk_pipe")
          # '|' alternation
          emitter.ori(T1, ZERO, 0x7C)
          emitter.bne(T0, T1, "rxc_chk_anchors")
          emitter.nop
          # Emit end-of-branch JMP chained onto S6
          emitter.sll(T2, S2, 3); emitter.addu(T2, S1, T2)
          emitter.ori(T3, ZERO, 5)
          emitter.sh(T3, 0, T2); emitter.sh(S6, 2, T2); emitter.sw(ZERO, 4, T2)
          emitter.move(S6, S2)
          emitter.addiu(S2, S2, 1)
          # Overwrite S5 (alt_hdr) to OP_SPLIT(out1 = S5 + 1, out2 = S2)
          emitter.sll(T2, S5, 3); emitter.addu(T2, S1, T2)
          emitter.ori(T3, ZERO, 1)
          emitter.sh(T3, 0, T2)
          emitter.addiu(T4, S5, 1); emitter.sh(T4, 2, T2)
          emitter.sw(S2, 4, T2)
          # Emit fresh alt_hdr = OP_JMP -> S2 + 1
          emitter.move(S5, S2)
          emitter.sll(T2, S2, 3); emitter.addu(T2, S1, T2)
          emitter.ori(T3, ZERO, 5); emitter.addiu(T4, S2, 1)
          emitter.sh(T3, 0, T2); emitter.sh(T4, 2, T2); emitter.sw(ZERO, 4, T2)
          emitter.move(S2, T4)
          emitter.ori(S3, ZERO, 0xFFFF)
          emitter.addiu(S0, S0, 1)
          emitter.jump("rxc_loop")
          emitter.nop

          emitter.label("rxc_chk_anchors")
          # '^' BOL (3) or '$' EOL (4)
          emitter.ori(T1, ZERO, 0x5E)
          emitter.beq(T0, T1, "rxc_emit_bol")
          emitter.ori(T1, ZERO, 0x24)
          emitter.beq(T0, T1, "rxc_emit_eol")
          emitter.nop

          # Regular atom (literal, '.', '\x', '[...]'): emit JMP header (last_start) + OP_ATOM(2)
          emitter.move(S3, S2)
          emitter.sll(T2, S2, 3); emitter.addu(T2, S1, T2)
          emitter.ori(T3, ZERO, 5); emitter.addiu(T4, S2, 1)
          emitter.sh(T3, 0, T2); emitter.sh(T4, 2, T2); emitter.sw(ZERO, 4, T2)
          emitter.ori(T3, ZERO, 2); emitter.addiu(T5, S2, 2)
          emitter.sh(T3, 8, T2); emitter.sh(T5, 10, T2); emitter.sw(S0, 12, T2)
          emitter.move(S2, T5)
          emitter.move(A0, S0)
          emitter.call("Citrine_RegexAtomEnd")
          emitter.move(S0, V0)
          emitter.jump("rxc_loop")
          emitter.nop

          emitter.label("rxc_emit_bol")
          emitter.ori(T3, ZERO, 3)
          emitter.jump("rxc_emit_zwa")
          emitter.nop
          emitter.label("rxc_emit_eol")
          emitter.ori(T3, ZERO, 4)
          emitter.label("rxc_emit_zwa")
          emitter.sll(T2, S2, 3); emitter.addu(T2, S1, T2)
          emitter.addiu(T4, S2, 1)
          emitter.sh(T3, 0, T2); emitter.sh(T4, 2, T2); emitter.sw(ZERO, 4, T2)
          emitter.move(S2, T4)
          emitter.ori(S3, ZERO, 0xFFFF)
          emitter.label("rxc_skip_ch")
          emitter.addiu(S0, S0, 1)
          emitter.jump("rxc_loop")
          emitter.nop

          emitter.label("rxc_finish")
          # Close any unclosed '(' groups and patch top-level end_jmp_head -> S2
          emitter.label("rxc_close_rem")
          emitter.ori(T2, ZERO, 0xFFFF)
          emitter.beq(S6, T2, "rxc_rem_popped")
          emitter.nop
          emitter.sll(T3, S6, 3); emitter.addu(T3, S1, T3)
          emitter.lhu(T4, 2, T3)
          emitter.sh(S2, 2, T3)
          emitter.move(S6, T4)
          emitter.jump("rxc_close_rem")
          emitter.nop
          emitter.label("rxc_rem_popped")
          emitter.blez(S7, "rxc_emit_match")
          emitter.nop
          emitter.addiu(S7, S7, -1)
          emitter.sll(T2, S7, 3); emitter.addu(T2, SP, T2)
          emitter.lhu(S4, 0, T2); emitter.lhu(S5, 2, T2); emitter.lhu(S6, 4, T2)
          emitter.jump("rxc_close_rem")
          emitter.nop

          emitter.label("rxc_emit_match")
          emitter.sll(T2, S2, 3); emitter.addu(T2, S1, T2)
          emitter.sh(ZERO, 0, T2); emitter.sh(ZERO, 2, T2); emitter.sw(ZERO, 4, T2)
          emitter.addiu(V0, S2, 1)

          emitter.lw(S7, 124, SP)
          emitter.lw(S6, 128, SP)
          emitter.lw(S5, 132, SP)
          emitter.lw(S4, 136, SP)
          emitter.lw(S3, 140, SP)
          emitter.lw(S2, 144, SP)
          emitter.lw(S1, 148, SP)
          emitter.lw(S0, 152, SP)
          emitter.lw(RA, 156, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 160)

          # --- Internal helper: Citrine_RegexAtomEnd(A0 = atom_ptr) -> V0 = next_pat ---
          emitter.label("Citrine_RegexAtomEnd")
          emitter.lbu(T0, 0, A0)
          emitter.ori(T1, ZERO, 0x5C) # '\\'
          emitter.bne(T0, T1, "rxe_chk_brk")
          emitter.nop
          emitter.lbu(T2, 1, A0)
          emitter.beqz(T2, "rxe_plus1")
          emitter.nop
          emitter.addiu(V0, A0, 2)
          emitter.jr(RA)
          emitter.nop
          emitter.label("rxe_chk_brk")
          emitter.ori(T1, ZERO, 0x5B) # '['
          emitter.bne(T0, T1, "rxe_plus1")
          emitter.nop
          emitter.addiu(T2, A0, 1)
          emitter.lbu(T3, 0, T2)
          emitter.ori(T1, ZERO, 0x5E) # '^'
          emitter.bne(T3, T1, "rxe_brk_loop")
          emitter.nop
          emitter.addiu(T2, T2, 1)
          emitter.label("rxe_brk_loop")
          emitter.lbu(T3, 0, T2)
          emitter.beqz(T3, "rxe_brk_end")
          emitter.nop
          emitter.ori(T1, ZERO, 0x5D) # ']'
          emitter.beq(T3, T1, "rxe_brk_found")
          emitter.nop
          emitter.addiu(T2, T2, 1)
          emitter.jump("rxe_brk_loop")
          emitter.label("rxe_brk_found")
          emitter.addiu(V0, T2, 1)
          emitter.jr(RA)
          emitter.nop
          emitter.label("rxe_brk_end")
          emitter.move(V0, T2)
          emitter.jr(RA)
          emitter.nop
          emitter.label("rxe_plus1")
          emitter.addiu(V0, A0, 1)
          emitter.jr(RA)
          emitter.nop

          # --- Internal helper: Citrine_RegexAtomMatch(A0 = atom_ptr, A1 = char_byte) -> V0 = 0 or 1 ---
          emitter.label("Citrine_RegexAtomMatch")
          emitter.beqz(A1, "rxam_no")
          emitter.nop
          emitter.lbu(T0, 0, A0)
          # 1. Wildcard '.' (0x2E) -> matches anything except '\n' (0x0A)
          emitter.ori(T1, ZERO, 0x2E)
          emitter.bne(T0, T1, "rxam_chk_esc")
          emitter.nop
          emitter.ori(T1, ZERO, 0x0A)
          emitter.beq(A1, T1, "rxam_no")
          emitter.nop
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop

          # 2. Escape sequences: \d, \D, \w, \W, \s, \S, or literal
          emitter.label("rxam_chk_esc")
          emitter.ori(T1, ZERO, 0x5C) # '\\'
          emitter.bne(T0, T1, "rxam_chk_brk")
          emitter.nop
          emitter.lbu(T2, 1, A0)
          # \d (0x64) / \D (0x44)
          emitter.ori(T1, ZERO, 0x64)
          emitter.beq(T2, T1, "rxam_digit")
          emitter.ori(T1, ZERO, 0x44)
          emitter.beq(T2, T1, "rxam_not_digit")
          # \s (0x73) / \S (0x53)
          emitter.ori(T1, ZERO, 0x73)
          emitter.beq(T2, T1, "rxam_space")
          emitter.ori(T1, ZERO, 0x53)
          emitter.beq(T2, T1, "rxam_not_space")
          # \w (0x77) / \W (0x57)
          emitter.ori(T1, ZERO, 0x77)
          emitter.beq(T2, T1, "rxam_word")
          emitter.ori(T1, ZERO, 0x57)
          emitter.beq(T2, T1, "rxam_not_word")
          emitter.nop
          # Escaped literal
          emitter.beq(T2, A1, "rxam_yes")
          emitter.nop
          emitter.jump("rxam_no")

          emitter.label("rxam_digit")
          emitter.addiu(T3, A1, -0x30)
          emitter.sltiu(V0, T3, 10)
          emitter.jr(RA)
          emitter.nop

          emitter.label("rxam_not_digit")
          emitter.addiu(T3, A1, -0x30)
          emitter.sltiu(V0, T3, 10)
          emitter.xori(V0, V0, 1)
          emitter.jr(RA)
          emitter.nop

          emitter.label("rxam_space")
          emitter.ori(T3, ZERO, 0x20)
          emitter.beq(A1, T3, "rxam_yes")
          emitter.addiu(T3, A1, -9)
          emitter.sltiu(T3, T3, 5) # \t..\r (9..13)
          emitter.bnez(T3, "rxam_yes")
          emitter.nop
          emitter.jump("rxam_no")

          emitter.label("rxam_not_space")
          emitter.ori(T3, ZERO, 0x20)
          emitter.beq(A1, T3, "rxam_no")
          emitter.addiu(T3, A1, -9)
          emitter.sltiu(T3, T3, 5)
          emitter.bnez(T3, "rxam_no")
          emitter.nop
          emitter.jump("rxam_yes")

          emitter.label("rxam_word")
          emitter.addiu(T3, A1, -0x30)
          emitter.sltiu(T3, T3, 10)
          emitter.bnez(T3, "rxam_yes")
          emitter.addiu(T3, A1, -0x41)
          emitter.sltiu(T3, T3, 26)
          emitter.bnez(T3, "rxam_yes")
          emitter.addiu(T3, A1, -0x61)
          emitter.sltiu(T3, T3, 26)
          emitter.bnez(T3, "rxam_yes")
          emitter.ori(T3, ZERO, 0x5F) # '_'
          emitter.beq(A1, T3, "rxam_yes")
          emitter.nop
          emitter.jump("rxam_no")

          emitter.label("rxam_not_word")
          emitter.addiu(T3, A1, -0x30)
          emitter.sltiu(T3, T3, 10)
          emitter.bnez(T3, "rxam_no")
          emitter.addiu(T3, A1, -0x41)
          emitter.sltiu(T3, T3, 26)
          emitter.bnez(T3, "rxam_no")
          emitter.addiu(T3, A1, -0x61)
          emitter.sltiu(T3, T3, 26)
          emitter.bnez(T3, "rxam_no")
          emitter.ori(T3, ZERO, 0x5F)
          emitter.beq(A1, T3, "rxam_no")
          emitter.nop
          emitter.jump("rxam_yes")

          # 3. Bracket character class [...] / [^...]
          emitter.label("rxam_chk_brk")
          emitter.ori(T1, ZERO, 0x5B) # '['
          emitter.bne(T0, T1, "rxam_lit")
          emitter.nop
          emitter.addiu(T2, A0, 1)
          emitter.move(T6, ZERO) # invert = 0
          emitter.lbu(T3, 0, T2)
          emitter.ori(T1, ZERO, 0x5E) # '^'
          emitter.bne(T3, T1, "rxam_brk_init")
          emitter.nop
          emitter.ori(T6, ZERO, 1)
          emitter.addiu(T2, T2, 1)
          emitter.label("rxam_brk_init")
          emitter.move(T7, ZERO) # hit = 0
          emitter.label("rxam_brk_scan")
          emitter.lbu(T3, 0, T2)
          emitter.beqz(T3, "rxam_brk_fin")
          emitter.ori(T1, ZERO, 0x5D) # ']'
          emitter.beq(T3, T1, "rxam_brk_fin")
          emitter.nop
          # Check range c1-c2
          emitter.lbu(T4, 1, T2)
          emitter.ori(T1, ZERO, 0x2D) # '-'
          emitter.bne(T4, T1, "rxam_brk_single")
          emitter.nop
          emitter.lbu(T5, 2, T2)
          emitter.beqz(T5, "rxam_brk_single")
          emitter.ori(T1, ZERO, 0x5D)
          emitter.beq(T5, T1, "rxam_brk_single")
          emitter.nop
          emitter.sltu(T8, A1, T3)
          emitter.bnez(T8, "rxam_brk_rng_next")
          emitter.sltu(T8, T5, A1)
          emitter.bnez(T8, "rxam_brk_rng_next")
          emitter.nop
          emitter.ori(T7, ZERO, 1)
          emitter.label("rxam_brk_rng_next")
          emitter.addiu(T2, T2, 3)
          emitter.jump("rxam_brk_scan")

          emitter.label("rxam_brk_single")
          emitter.bne(T3, A1, "rxam_brk_s_next")
          emitter.nop
          emitter.ori(T7, ZERO, 1)
          emitter.label("rxam_brk_s_next")
          emitter.addiu(T2, T2, 1)
          emitter.jump("rxam_brk_scan")

          emitter.label("rxam_brk_fin")
          emitter.xor_(V0, T7, T6)
          emitter.jr(RA)
          emitter.nop

          # 4. Ordinary literal byte
          emitter.label("rxam_lit")
          emitter.beq(T0, A1, "rxam_yes")
          emitter.nop

          emitter.label("rxam_no")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop

          emitter.label("rxam_yes")
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop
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
        when "Citrine_StringToI" # A0 = str -> V0 = Int32
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "stoi_ws")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("stoi_ws")
          emitter.lbu(T1, 0, A0)
          emitter.beqz(T1, "stoi_zero")
          emitter.nop
          emitter.ori(T2, ZERO, 32)
          emitter.sltu(T3, T2, T1)
          emitter.bnez(T3, "stoi_sign")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.jump("stoi_ws")
          emitter.nop
          emitter.label("stoi_sign")
          emitter.ori(T4, ZERO, 1) # sign = +1
          emitter.ori(T2, ZERO, 0x2D) # '-'
          emitter.bne(T1, T2, "stoi_chk_plus")
          emitter.nop
          emitter.li(T4, -1)
          emitter.addiu(A0, A0, 1)
          emitter.jump("stoi_digits_init")
          emitter.nop
          emitter.label("stoi_chk_plus")
          emitter.ori(T2, ZERO, 0x2B) # '+'
          emitter.bne(T1, T2, "stoi_digits_init")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.label("stoi_digits_init")
          emitter.move(V0, ZERO)
          emitter.ori(T5, ZERO, 10)
          emitter.label("stoi_loop")
          emitter.lbu(T1, 0, A0)
          emitter.ori(T2, ZERO, 0x5F) # '_' separator
          emitter.beq(T1, T2, "stoi_skip_us")
          emitter.nop
          emitter.addiu(T6, T1, -48)
          emitter.sltiu(T7, T6, 10)
          emitter.beqz(T7, "stoi_apply_sign")
          emitter.nop
          emitter.mult(V0, T5)
          emitter.mflo(V0)
          emitter.addu(V0, V0, T6)
          emitter.label("stoi_skip_us")
          emitter.addiu(A0, A0, 1)
          emitter.jump("stoi_loop")
          emitter.nop
          emitter.label("stoi_apply_sign")
          emitter.bgtz(T4, "stoi_ret")
          emitter.nop
          emitter.subu(V0, ZERO, V0)
          emitter.label("stoi_ret")
          emitter.jr(RA)
          emitter.nop
          emitter.label("stoi_zero")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_StringToF" # A0 = str -> V0 = IEEE-754 Float32 bits
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "stof_ws")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("stof_ws")
          emitter.lbu(T1, 0, A0)
          emitter.beqz(T1, "stof_zero")
          emitter.nop
          emitter.ori(T2, ZERO, 32)
          emitter.sltu(T3, T2, T1)
          emitter.bnez(T3, "stof_sign")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.jump("stof_ws")
          emitter.nop
          emitter.label("stof_sign")
          emitter.move(T8, ZERO) # neg_flag = 0
          emitter.ori(T2, ZERO, 0x2D)
          emitter.bne(T1, T2, "stof_chk_p")
          emitter.nop
          emitter.ori(T8, ZERO, 1)
          emitter.addiu(A0, A0, 1)
          emitter.jump("stof_int_init")
          emitter.nop
          emitter.label("stof_chk_p")
          emitter.ori(T2, ZERO, 0x2B)
          emitter.bne(T1, T2, "stof_int_init")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.label("stof_int_init")
          emitter.mtc1(ZERO, F0) # acc = 0.0f
          emitter.lui(T5, 0x4120) # 10.0f
          emitter.mtc1(T5, F2)
          emitter.label("stof_int_loop")
          emitter.lbu(T1, 0, A0)
          emitter.ori(T2, ZERO, 0x2E) # '.'
          emitter.beq(T1, T2, "stof_frac_init")
          emitter.nop
          emitter.addiu(T6, T1, -48)
          emitter.sltiu(T7, T6, 10)
          emitter.beqz(T7, "stof_apply_sign")
          emitter.nop
          emitter.mtc1(T6, F1)
          emitter.cvt_s_w(F1, F1)
          emitter.mul_s(F0, F0, F2)
          emitter.add_s(F0, F0, F1)
          emitter.addiu(A0, A0, 1)
          emitter.jump("stof_int_loop")
          emitter.nop
          emitter.label("stof_frac_init")
          emitter.addiu(A0, A0, 1)
          emitter.lui(T5, 0x3DCCCCCD >> 16)
          emitter.ori(T5, T5, 0xCCCD) # 0.1f
          emitter.mtc1(T5, F3)        # scale = 0.1f
          emitter.mtc1(T5, F4)        # factor = 0.1f
          emitter.label("stof_frac_loop")
          emitter.lbu(T1, 0, A0)
          emitter.addiu(T6, T1, -48)
          emitter.sltiu(T7, T6, 10)
          emitter.beqz(T7, "stof_apply_sign")
          emitter.nop
          emitter.mtc1(T6, F1)
          emitter.cvt_s_w(F1, F1)
          emitter.mul_s(F1, F1, F3)
          emitter.add_s(F0, F0, F1)
          emitter.mul_s(F3, F3, F4)
          emitter.addiu(A0, A0, 1)
          emitter.jump("stof_frac_loop")
          emitter.nop
          emitter.label("stof_apply_sign")
          emitter.beqz(T8, "stof_done")
          emitter.nop
          emitter.neg_s(F0, F0)
          emitter.label("stof_done")
          emitter.mfc1(V0, F0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("stof_zero")
          emitter.move(V0, ZERO)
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
