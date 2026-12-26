module Citrine
  module ISO
    class RuntimeSubroutines
      def self.emit_value_format_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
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
          emitter.ori(T0, T0, 0x0008)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "valeq_no")
          emitter.nop
          emitter.lui(T0, 0x0080)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "valeq_a0_chk_heap")
          emitter.nop
          emitter.andi(T1, A0, 0x3)
          emitter.bnez(T1, "valeq_no")
          emitter.nop
          emitter.lw(T2, -8, A0)
          emitter.li(T3, 0x8000F005_u32)
          emitter.beq(T2, T3, "valeq_a0_str")
          emitter.nop
          emitter.jump("valeq_no")
          emitter.nop
          emitter.label("valeq_a0_chk_heap")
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
          emitter.ori(T0, T0, 0x0008)
          emitter.sltu(T1, A1, T0)
          emitter.bnez(T1, "valeq_no")
          emitter.nop
          emitter.lui(T0, 0x0080)
          emitter.sltu(T1, A1, T0)
          emitter.beqz(T1, "valeq_a1_chk_heap")
          emitter.nop
          emitter.andi(T1, A1, 0x3)
          emitter.bnez(T1, "valeq_no")
          emitter.nop
          emitter.lw(T2, -8, A1)
          emitter.li(T3, 0x8000F005_u32)
          emitter.beq(T2, T3, "valeq_a1_str")
          emitter.nop
          emitter.jump("valeq_no")
          emitter.nop
          emitter.label("valeq_a1_chk_heap")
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
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.call("ts_format_to_ptr")
          # If V0 is already a persistent .rodata (0x00500000..0x007FFFFF) or Heap (0x00A00000..0x01BFFFFF) String, return directly!
          emitter.lui(T1, 0x0050)
          emitter.sltu(T2, V0, T1)
          emitter.bnez(T2, "ts_copy_to_heap")
          emitter.nop
          emitter.lui(T1, 0x01C0)
          emitter.sltu(T2, V0, T1)
          emitter.bnez(T2, "ts_ret_direct")
          emitter.nop

          emitter.label("ts_copy_to_heap")
          emitter.move(S0, V0)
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
          emitter.label("ts_ret_direct")
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)

          # Shared Leaf Formatter: ts_format_to_ptr(A0 = val, A1 = hint) -> V0 = NUL-terminated char*
          emitter.label("ts_format_to_ptr")
          emitter.lui(T0, 0x7000)
          emitter.ori(T0, T0, 0x0300) # 32-byte temporary formatting buffer at 0x70000300

          # Hint 4: Polymorphic Object — return A0 directly if .rodata, Scratch, or Heap String (0xF005)!
          emitter.ori(T3, ZERO, 4)
          emitter.bne(A1, T3, "ts_chk_nil")
          emitter.nop
          emitter.lui(T4, 0x0050)
          emitter.ori(T4, T4, 0x0008)
          emitter.sltu(T5, A0, T4)
          emitter.bnez(T5, "ts_poly_chk_scr")
          emitter.nop
          emitter.lui(T4, 0x0080)
          emitter.sltu(T5, A0, T4)
          emitter.beqz(T5, "ts_poly_chk_heap")
          emitter.nop
          emitter.andi(T5, A0, 0x3)
          emitter.bnez(T5, "ts_int_entry")
          emitter.nop
          emitter.lw(T4, -8, A0)
          emitter.li(T5, 0x8000F005_u32)
          emitter.bne(T4, T5, "ts_int_entry")
          emitter.nop
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("ts_poly_chk_scr")
          emitter.andi(T5, A0, 0xF)
          emitter.bnez(T5, "ts_int_entry")
          emitter.nop
          emitter.lui(T4, 0x0040)
          emitter.sltu(T5, A0, T4)
          emitter.bnez(T5, "ts_int_entry")
          emitter.nop
          emitter.lui(T4, 0x0048)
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
          emitter.move(V0, T0)
          emitter.jr(RA)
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
          emitter.move(V0, T0)
          emitter.jr(RA)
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
          emitter.move(V0, T0)
          emitter.jr(RA)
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
          emitter.move(V0, T0)
          emitter.jr(RA)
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
          emitter.nop

          # Hint 0: Signed Int32
          emitter.label("ts_int_entry")
          emitter.move(T1, A0)
          emitter.bnez(T1, "ts_non_zero")
          emitter.nop
          emitter.ori(T2, ZERO, 0x30) # '0'
          emitter.sb(T2, 0, T0)
          emitter.sb(ZERO, 1, T0)
          emitter.move(V0, T0)
          emitter.jr(RA)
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
          emitter.beqz(T6, "ts_fmt_ret")
          emitter.nop
          emitter.ori(T5, ZERO, 0x2D) # '-'
          emitter.addiu(T3, T3, -1)
          emitter.sb(T5, 0, T3)

          emitter.label("ts_fmt_ret")
          emitter.move(V0, T3)
          emitter.jr(RA)
          emitter.nop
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
          emitter.ori(T4, ZERO, 1)    # sign = +1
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
          emitter.mtc1(ZERO, F0)  # acc = 0.0f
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
