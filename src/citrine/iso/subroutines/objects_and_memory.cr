require "../../runtime/memory_map"

module Citrine
  module ISO
    class RuntimeSubroutines
      def self.emit_objects_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
        when "Citrine_ObjectNew" # A0 = class_id (with optional FLAG_HAS_FINALIZER), A1 = field_count, A2 = is_struct
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.move(S0, A0) # class_id | flags
          emitter.move(S1, A1) # field_count

          emitter.bgtz(S1, "obj_fc_pos")
          emitter.nop
          emitter.ori(S1, ZERO, 1)
          emitter.label("obj_fc_pos")

          emitter.sll(T1, S1, 2)
          emitter.addiu(T1, T1, 15)
          emitter.addiu(T2, ZERO, -16)
          emitter.and_(T1, T1, T2) # payload_bytes (16B aligned, full 32-bit mask)

          emitter.beqz(A2, "obj_alloc_heap")
          emitter.nop

          # Tier 1 Per-Frame Scratch Pool Allocation (0x00400000..0x0047FFFF) for structs!
          emitter.lui(T0, 0x7000)
          emitter.lw(T2, 0xA0, T0)
          emitter.bnez(T2, "obj_scr_ready")
          emitter.nop
          emitter.lui(T2, (SCRATCH_BASE >> 16).to_i32)
          emitter.label("obj_scr_ready")
          emitter.addiu(V0, T2, 16)
          emitter.addu(T3, V0, T1)
          emitter.lui(T4, (SCRATCH_LIMIT >> 16).to_i32)
          emitter.addiu(T4, T4, -16) # SCRATCH_SAFE_LIMIT (0x0047FFF0: preserve top 16B guard canary!)
          emitter.sltu(T4, T3, T4)
          emitter.bnez(T4, "obj_scr_in_bounds")
          emitter.nop
          # Mid-frame scratch exhaustion: spill safely onto Managed GC Heap (preserving FLAG_IS_STRUCT)
          # instead of wrapping over live in-frame structs!
          emitter.lui(T4, 0x2000) # FLAG_IS_STRUCT
          emitter.or_(S0, S0, T4)
          emitter.jump("obj_alloc_heap")
          emitter.nop

          emitter.label("obj_scr_in_bounds")
          emitter.sw(T3, 0xA0, T0)

          emitter.li(T4, MAGIC_ALIVE)
          emitter.sw(T4, -16, V0)
          emitter.sw(T1, -12, V0)
          emitter.lui(T4, 0x2000) # FLAG_IS_STRUCT (preserved on Heap promotion for structural ==)
          emitter.or_(T4, S0, T4)
          emitter.sw(T4, -8, V0)
          emitter.sw(S1, -4, V0)

          emitter.move(T3, V0)
          emitter.label("obj_scr_zero")
          emitter.blez(T1, "obj_new_done")
          emitter.nop
          emitter.sq(ZERO, 0, T3)
          emitter.addiu(T3, T3, 16)
          emitter.addiu(T1, T1, -16)
          emitter.jump("obj_scr_zero")
          emitter.nop

          emitter.label("obj_alloc_heap")
          emitter.move(A0, T1)
          emitter.call("Citrine_PointerMalloc")
          emitter.sw(S0, -8, V0) # class_id | flags
          emitter.sw(S1, -4, V0) # field_count

          emitter.label("obj_new_done")
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_ObjectGetField" # A0 = obj_ptr, A1 = field_idx
          emitter.lui(T1, 0x0010)
          emitter.sltu(T1, A0, T1)
          emitter.beqz(T1, "obj_get_nonnull")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("obj_get_nonnull")
          emitter.lw(T2, -16, A0)
          emitter.li(T3, MAGIC_FREED)
          emitter.beq(T2, T3, "obj_get_uaf")
          emitter.nop
          emitter.sll(T0, A1, 2)
          emitter.addu(T0, A0, T0)
          emitter.lw(V0, 0, T0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("obj_get_uaf")
          emitter.jump("Citrine_UafTrap")
          emitter.nop
        when "Citrine_ObjectSetField" # A0 = obj_ptr, A1 = field_idx, A2 = val
          emitter.lui(T1, 0x0010)
          emitter.sltu(T1, A0, T1)
          emitter.beqz(T1, "obj_set_nonnull")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("obj_set_nonnull")
          emitter.lw(T2, -16, A0)
          emitter.li(T3, MAGIC_FREED)
          emitter.beq(T2, T3, "obj_set_uaf")
          emitter.nop
          # If target object is on Managed Heap (>= HEAP_BASE) and val is in Tier-1 Scratch, promote val to Heap!
          emitter.lui(T1, (HEAP_BASE >> 16).to_i32)
          emitter.sltu(T1, A0, T1)
          emitter.bnez(T1, "obj_set_direct")
          emitter.nop
          emitter.lui(T1, 0x0048)
          emitter.sltu(T1, A2, T1)
          emitter.beqz(T1, "obj_set_direct")
          emitter.nop
          emitter.lui(T1, (SCRATCH_BASE >> 16).to_i32)
          emitter.sltu(T1, A2, T1)
          emitter.bnez(T1, "obj_set_direct")
          emitter.nop
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.move(A0, A2)
          # If target container S0 lives below the active VM context/overlay watermark W,
          # promote into pre-watermark free slots (< W) first so host mutations never pin [W..heap_top)!
          emitter.lui(T0, MM::SPRAM_UPPER16)
          emitter.lw(T1, MM::SPRAM_CONTEXT_DEPTH, T0)
          emitter.blez(T1, "obj_set_prom_std")
          emitter.nop
          emitter.addiu(T1, T1, -1)
          emitter.sll(T1, T1, 2)
          emitter.addu(T1, T0, T1)
          emitter.lw(T2, MM::SPRAM_CONTEXT_STACK, T1)
          emitter.sltu(T3, S0, T2)
          emitter.beqz(T3, "obj_set_prom_std")
          emitter.nop
          emitter.call("Citrine_PromoteScratchPreWm")
          emitter.j("obj_set_prom_done")
          emitter.nop
          emitter.label("obj_set_prom_std")
          emitter.call("Citrine_PromoteScratchIfNeeded")
          emitter.label("obj_set_prom_done")
          emitter.sll(T0, S1, 2)
          emitter.addu(T0, S0, T0)
          emitter.sw(V0, 0, T0)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)

          emitter.label("obj_set_direct")
          emitter.sll(T0, A1, 2)
          emitter.addu(T0, A0, T0)
          emitter.sw(A2, 0, T0)
          emitter.move(V0, A2)
          emitter.jr(RA)
          emitter.nop
          emitter.label("obj_set_uaf")
          emitter.jump("Citrine_UafTrap")
          emitter.nop
        when "Citrine_StructCopy" # A0 = src_obj -> V0 = copied struct in Tier 1 Scratch Pool
          emitter.beqz(A0, "struct_copy_null")
          emitter.nop
          emitter.lui(T1, 0x0010)
          emitter.sltu(T1, A0, T1)
          emitter.bnez(T1, "struct_copy_null")
          emitter.nop

          # Read actual payload_bytes from src header (-12(A0)), fallback to 32 if untagged
          emitter.lw(T1, -16, A0)
          emitter.li(T2, MAGIC_ALIVE)
          emitter.beq(T1, T2, "sc_has_hdr")
          emitter.nop
          emitter.ori(T3, ZERO, 32)
          emitter.move(T6, ZERO)
          emitter.ori(T7, ZERO, 8)
          emitter.jump("sc_alloc")
          emitter.nop

          emitter.label("sc_has_hdr")
          emitter.lw(T3, -12, A0)      # payload_bytes
          emitter.lw(T6, -8, A0)       # class_id
          emitter.andi(T6, T6, 0xFFFF) # strip heap flags
          emitter.lw(T7, -4, A0)       # field_count

          emitter.label("sc_alloc")
          emitter.lui(T8, 0x2000) # ensure FLAG_IS_STRUCT is always preserved on copies
          emitter.or_(T6, T6, T8)
          emitter.lui(T0, 0x7000)
          emitter.lw(T2, 0xA0, T0)
          emitter.bnez(T2, "sc_scr_ready")
          emitter.nop
          emitter.lui(T2, (SCRATCH_BASE >> 16).to_i32)
          emitter.label("sc_scr_ready")
          emitter.addiu(V0, T2, 16)
          emitter.addu(T4, V0, T3)
          emitter.lui(T5, (SCRATCH_LIMIT >> 16).to_i32)
          emitter.addiu(T5, T5, -16) # SCRATCH_SAFE_LIMIT (0x0047FFF0: preserve top 16B guard canary!)
          emitter.sltu(T5, T4, T5)
          emitter.bnez(T5, "sc_scr_ok")
          emitter.nop

          # Mid-frame scratch exhaustion: spill struct copy onto Managed GC Heap instead of wrapping over live structs!
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)
          emitter.sw(S3, 12, SP)
          emitter.move(S0, A0) # src_ptr
          emitter.move(S1, T3) # payload_bytes
          emitter.move(S2, T6) # class_id | FLAG_IS_STRUCT
          emitter.move(S3, T7) # field_count
          emitter.move(A0, S1)
          emitter.call("Citrine_PointerMalloc")
          emitter.sw(S2, -8, V0)
          emitter.sw(S3, -4, V0)
          emitter.move(T4, S0)
          emitter.move(T5, V0)
          emitter.move(T3, S1)
          emitter.label("sc_spill_copy")
          emitter.blez(T3, "sc_spill_done")
          emitter.nop
          emitter.lw(T1, 0, T4)
          emitter.sw(T1, 0, T5)
          emitter.addiu(T4, T4, 4)
          emitter.addiu(T5, T5, 4)
          emitter.addiu(T3, T3, -4)
          emitter.jump("sc_spill_copy")
          emitter.nop
          emitter.label("sc_spill_done")
          emitter.lw(S3, 12, SP)
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)

          emitter.label("sc_scr_ok")
          emitter.sw(T4, 0xA0, T0)

          emitter.li(T5, MAGIC_ALIVE)
          emitter.sw(T5, -16, V0)
          emitter.sw(T3, -12, V0)
          emitter.sw(T6, -8, V0)
          emitter.sw(T7, -4, V0)

          emitter.move(T4, A0)
          emitter.move(T5, V0)
          emitter.label("sc_copy_loop")
          emitter.blez(T3, "sc_done")
          emitter.nop
          emitter.lw(T1, 0, T4)
          emitter.sw(T1, 0, T5)
          emitter.addiu(T4, T4, 4)
          emitter.addiu(T5, T5, 4)
          emitter.addiu(T3, T3, -4)
          emitter.jump("sc_copy_loop")
          emitter.nop

          emitter.label("sc_done")
          emitter.jr(RA)
          emitter.nop

          emitter.label("struct_copy_null")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_TypeIsA" # A0 = obj, A1 = target_type_id -> V0 = 0 or 1
          # 1. Nil check (TypeKind::Nil = 0xF001)
          emitter.ori(T0, ZERO, 0xF001)
          emitter.bne(A1, T0, "tisa_not_nil_target")
          emitter.nop
          emitter.sltiu(V0, A0, 1)
          emitter.jr(RA)
          emitter.nop

          emitter.label("tisa_not_nil_target")
          # Check Scratch Pool [0x00400000..0x00480000) -> tagged struct/vec2!
          emitter.lui(T0, 0x0040)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "tisa_chk_scalar")
          emitter.nop
          emitter.lui(T0, 0x0048)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "tisa_chk_chunk")
          emitter.nop

          # Check .rodata Strings [0x00500008..0x00800000) stamped with 0x8000F005 at -8(A0)
          emitter.lui(T0, 0x0050)
          emitter.ori(T0, T0, 0x0008)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "tisa_chk_scalar")
          emitter.nop
          emitter.lui(T0, 0x0080)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "tisa_chk_heap")
          emitter.nop
          emitter.andi(T1, A0, 0x3)
          emitter.bnez(T1, "tisa_chk_scalar")
          emitter.nop
          emitter.lw(T2, -8, A0)
          emitter.li(T3, 0x8000F005_u32)
          emitter.beq(T2, T3, "tisa_is_str")
          emitter.nop
          emitter.jump("tisa_chk_scalar")
          emitter.nop

          # Check Managed Heap [0x00A00000..0x01C00000) -> includes Heap Strings (0xF005) & Objects!
          emitter.label("tisa_chk_heap")
          emitter.lui(T0, 0x00A0)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "tisa_chk_scalar")
          emitter.nop
          emitter.lui(T0, 0x01C0)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "tisa_chk_chunk")
          emitter.nop

          # Check SPRAM temporary buffer [0x70000300..0x700003C0)
          emitter.lui(T0, 0x7000)
          emitter.ori(T0, T0, 0x0300)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "tisa_chk_scalar")
          emitter.nop
          emitter.lui(T0, 0x7000)
          emitter.ori(T0, T0, 0x03C0)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "tisa_is_str")
          emitter.nop
          emitter.jump("tisa_chk_scalar")
          emitter.nop

          emitter.label("tisa_is_str")
          emitter.ori(T0, ZERO, 0xF005) # TypeKind::String
          emitter.xor_(V0, A1, T0)
          emitter.sltiu(V0, V0, 1)
          emitter.jr(RA)
          emitter.nop

          emitter.label("tisa_chk_chunk")
          emitter.andi(T1, A0, 0xF)
          emitter.bnez(T1, "tisa_chk_scalar")
          emitter.nop
          emitter.lw(T2, -16, A0)
          emitter.li(T3, MAGIC_ALIVE)
          emitter.beq(T2, T3, "tisa_chunk_alive")
          emitter.nop
          emitter.li(T3, MAGIC_MARKED)
          emitter.bne(T2, T3, "tisa_chk_scalar")
          emitter.nop
          emitter.label("tisa_chunk_alive")
          emitter.lw(T4, -8, A0)
          emitter.andi(T4, T4, 0xFFFF) # mask off FLAG_NO_SCAN / FLAG_HAS_FINALIZER!
          emitter.bnez(T4, "tisa_cmp_tag")
          emitter.nop
          emitter.ori(T4, ZERO, 0xF008)
          emitter.label("tisa_cmp_tag")
          emitter.xor_(V0, T4, A1)
          emitter.sltiu(V0, V0, 1)
          emitter.jr(RA)
          emitter.nop

          emitter.label("tisa_chk_scalar")
          emitter.beqz(A0, "tisa_ret_zero")
          emitter.nop
          emitter.ori(T0, ZERO, 0xF002) # Bool
          emitter.beq(A1, T0, "tisa_scalar_bool")
          emitter.ori(T0, ZERO, 0xF003) # Int32
          emitter.beq(A1, T0, "tisa_ret_one")
          emitter.ori(T0, ZERO, 0xF004) # Float32
          emitter.beq(A1, T0, "tisa_ret_one")
          emitter.ori(T0, ZERO, 0xF008) # Pointer (raw non-heap address)
          emitter.beq(A1, T0, "tisa_ret_one")
          emitter.ori(T0, ZERO, 0xF010) # Enum
          emitter.beq(A1, T0, "tisa_ret_one")
          emitter.nop
          emitter.jump("tisa_ret_zero")
          emitter.nop

          emitter.label("tisa_scalar_bool")
          emitter.sltiu(V0, A0, 2)
          emitter.jr(RA)
          emitter.nop

          emitter.label("tisa_ret_one")
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop

          emitter.label("tisa_ret_zero")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_MemoryIONew" # A0 = initial_cap -> V0 = MemoryIO heap object (0:buf, 4:pos, 8:size, 12:cap)
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.ori(T0, ZERO, 32)
          emitter.slt(T1, A0, T0)
          emitter.beqz(T1, "mio_cap_ok")
          emitter.move(S0, A0)
          emitter.move(S0, T0)
          emitter.label("mio_cap_ok")
          emitter.addiu(A0, S0, 16)
          emitter.call("Citrine_PointerMallocAtomic")
          emitter.move(S1, V0) # buf_ptr
          emitter.sb(ZERO, 0, S1)
          emitter.ori(A0, ZERO, 16)
          emitter.call("Citrine_PointerMalloc")
          emitter.ori(T0, ZERO, 0xF022)
          emitter.sw(T0, -8, V0)
          emitter.sw(S1, 0, V0)   # buf_ptr
          emitter.sw(ZERO, 4, V0) # pos = 0
          emitter.sw(ZERO, 8, V0) # size = 0
          emitter.sw(S0, 12, V0)  # cap
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_MemoryIOWriteByte" # A0 = io, A1 = byte -> V0 = io
          emitter.bnez(A0, "miowb_ok")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("miowb_ok")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.move(S0, A0)
          emitter.andi(S1, A1, 0xFF)
          emitter.lw(T0, 4, S0)  # pos
          emitter.lw(T1, 12, S0) # cap
          emitter.addiu(T2, T0, 2)
          emitter.sltu(T3, T2, T1)
          emitter.bnez(T3, "miowb_store")
          emitter.nop
          # Grow buffer 2x using atomic leaf buffer and recycle old buffer!
          emitter.sll(T4, T1, 1)
          emitter.sw(T4, 12, S0)
          emitter.addiu(A0, T4, 16)
          emitter.call("Citrine_PointerMallocAtomic")
          emitter.lw(T5, 0, S0) # old_buf
          emitter.lw(T6, 8, S0) # size
          emitter.sw(V0, 0, S0) # new_buf
          emitter.move(T7, T5)
          emitter.move(T8, V0)
          emitter.label("miowb_grow_cpy")
          emitter.blez(T6, "miowb_grow_done")
          emitter.nop
          emitter.lbu(T9, 0, T7)
          emitter.sb(T9, 0, T8)
          emitter.addiu(T7, T7, 1)
          emitter.addiu(T8, T8, 1)
          emitter.addiu(T6, T6, -1)
          emitter.jump("miowb_grow_cpy")
          emitter.nop
          emitter.label("miowb_grow_done")
          emitter.move(A0, T5)
          emitter.call("Citrine_PointerFree")

          emitter.label("miowb_store")
          emitter.lw(T5, 0, S0) # buf
          emitter.lw(T0, 4, S0) # pos
          emitter.addu(T6, T5, T0)
          emitter.sb(S1, 0, T6)
          emitter.addiu(T0, T0, 1)
          emitter.sw(T0, 4, S0)
          emitter.lw(T7, 8, S0) # size
          emitter.sltu(T8, T7, T0)
          emitter.beqz(T8, "miowb_sz_ok")
          emitter.nop
          emitter.sw(T0, 8, S0)
          emitter.move(T7, T0)
          emitter.label("miowb_sz_ok")
          emitter.addu(T6, T5, T7)
          emitter.sb(ZERO, 0, T6)
          emitter.move(V0, S0)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_MemoryIOWrite" # A0 = io, A1 = str -> V0 = io
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.lui(T0, 0x0010)
          emitter.sltu(T1, S0, T0)
          emitter.bnez(T1, "miow_done")
          emitter.sltu(T1, S1, T0)
          emitter.bnez(T1, "miow_done")
          emitter.nop
          emitter.label("miow_loop")
          emitter.lbu(A1, 0, S1)
          emitter.beqz(A1, "miow_done")
          emitter.nop
          emitter.move(A0, S0)
          emitter.call("Citrine_MemoryIOWriteByte")
          emitter.addiu(S1, S1, 1)
          emitter.jump("miow_loop")
          emitter.label("miow_done")
          emitter.move(V0, S0)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_MemoryIOPuts" # A0 = io, A1 = str -> V0 = io
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.move(S0, A0)
          emitter.call("Citrine_MemoryIOWrite")
          emitter.move(A0, S0)
          emitter.ori(A1, ZERO, 10) # '\n'
          emitter.call("Citrine_MemoryIOWriteByte")
          emitter.move(V0, S0)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_MemoryIOToS" # A0 = io -> V0 = String
          emitter.bnez(A0, "miotos_ok")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("miotos_ok")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.move(S0, A0)
          emitter.lw(T0, 8, S0) # size
          emitter.addiu(A0, T0, 1)
          emitter.call("Citrine_StringAlloc")
          emitter.lw(T0, 8, S0)
          emitter.lw(T1, 0, S0) # buf
          emitter.move(T2, V0)
          emitter.label("miotos_cpy")
          emitter.blez(T0, "miotos_done")
          emitter.nop
          emitter.lbu(T3, 0, T1)
          emitter.sb(T3, 0, T2)
          emitter.addiu(T1, T1, 1)
          emitter.addiu(T2, T2, 1)
          emitter.addiu(T0, T0, -1)
          emitter.jump("miotos_cpy")
          emitter.label("miotos_done")
          emitter.sb(ZERO, 0, T2)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_MemoryIORewind" # A0 = io -> pos = 0
          emitter.beqz(A0, "miorw_done")
          emitter.nop
          emitter.sw(ZERO, 4, A0)
          emitter.label("miorw_done")
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_MemoryIOPos" # A0 = io -> V0 = pos
          emitter.beqz(A0, "miopos_z")
          emitter.nop
          emitter.lw(V0, 4, A0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("miopos_z")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_MemoryIOSize" # A0 = io -> V0 = size
          emitter.beqz(A0, "miosz_z")
          emitter.nop
          emitter.lw(V0, 8, A0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("miosz_z")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_MemoryIOClear" # A0 = io -> pos = 0, size = 0
          emitter.beqz(A0, "mioclr_done")
          emitter.nop
          emitter.sw(ZERO, 4, A0)
          emitter.sw(ZERO, 8, A0)
          emitter.lw(T0, 0, A0)
          emitter.beqz(T0, "mioclr_done")
          emitter.nop
          emitter.sb(ZERO, 0, T0)
          emitter.label("mioclr_done")
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_MathCos" # A0 = angle_rad (Float32) -> V0 = cos(angle_rad) (Float32)
          emitter.mtc1(A0, F1)
          emitter.lui(T0, 0x3FC9)
          emitter.ori(T0, T0, 0x0FDB) # PI / 2 = 1.5707963f
          emitter.mtc1(T0, F2)
          emitter.add_s(F1, F1, F2)
          emitter.mfc1(A0, F1)
          emitter.jump("Citrine_MathSin")
        when "Citrine_MathSin" # A0 = angle_rad (Float32) -> V0 = sin(angle_rad) (Float32)
          emitter.mtc1(A0, F1)
          # Range-reduce modulo 2*PI into [-PI, +PI]
          emitter.lui(T0, 0x3E22)
          emitter.ori(T0, T0, 0xF983) # 1 / (2*PI) = 0.15915494f
          emitter.mtc1(T0, F2)
          emitter.mul_s(F3, F1, F2)
          emitter.cvt_w_s(F3, F3)
          emitter.cvt_s_w(F3, F3)
          emitter.lui(T0, 0x40C9)
          emitter.ori(T0, T0, 0x0FDB) # 2*PI = 6.2831853f
          emitter.mtc1(T0, F4)
          emitter.mul_s(F3, F3, F4)
          emitter.sub_s(F1, F1, F3)

          emitter.lui(T0, 0x4049)
          emitter.ori(T0, T0, 0x0FDB) # PI = 3.1415927f
          emitter.mtc1(T0, F5)
          emitter.c_lt_s(F5, F1) # F1 > PI?
          emitter.bc1f("msin_chk_lo")
          emitter.nop
          emitter.sub_s(F1, F1, F4)
          emitter.label("msin_chk_lo")
          emitter.neg_s(F6, F5)  # -PI
          emitter.c_lt_s(F1, F6) # F1 < -PI?
          emitter.bc1f("msin_fold_half")
          emitter.nop
          emitter.add_s(F1, F1, F4)

          # Fold [-PI, PI] into [-PI/2, PI/2] using sin(x) = sin(PI - x) / sin(-PI - x)
          emitter.label("msin_fold_half")
          emitter.lui(T0, 0x3FC9)
          emitter.ori(T0, T0, 0x0FDB) # PI/2
          emitter.mtc1(T0, F2)
          emitter.c_lt_s(F2, F1) # F1 > PI/2?
          emitter.bc1f("msin_fold_neg_half")
          emitter.nop
          emitter.sub_s(F1, F5, F1)
          emitter.jump("msin_poly")
          emitter.label("msin_fold_neg_half")
          emitter.neg_s(F3, F2)  # -PI/2
          emitter.c_lt_s(F1, F3) # F1 < -PI/2?
          emitter.bc1f("msin_poly")
          emitter.nop
          emitter.sub_s(F1, F6, F1)

          # 5th-order polynomial: sin(x) = x * (1 - x^2 * (1/6 - x^2 * (1/120)))
          emitter.label("msin_poly")
          emitter.mul_s(F2, F1, F1) # x^2
          emitter.lui(T0, 0x3C08)
          emitter.ori(T0, T0, 0x8889) # 1/120
          emitter.mtc1(T0, F3)
          emitter.mul_s(F3, F2, F3)
          emitter.lui(T0, 0x3E2A)
          emitter.ori(T0, T0, 0xAAAB) # 1/6
          emitter.mtc1(T0, F4)
          emitter.sub_s(F3, F4, F3)
          emitter.mul_s(F3, F2, F3)
          emitter.lui(T0, 0x3F80) # 1.0f
          emitter.mtc1(T0, F4)
          emitter.sub_s(F3, F4, F3)
          emitter.mul_s(F0, F1, F3)
          emitter.mfc1(V0, F0)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_VU0BatchTransform" # A0 = pts_arr, A1 = mat_arr -> V0 = Array(Vector3)
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # pts_arr
          emitter.sw(S1, 36, SP) # mat_arr
          emitter.sw(S2, 32, SP) # out_arr
          emitter.sw(S3, 28, SP) # idx
          emitter.sw(S4, 24, SP) # count

          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.call("Citrine_ArraySize")
          emitter.move(S4, V0)
          emitter.move(A0, S4)
          emitter.call("Citrine_ArrayNew")
          emitter.move(S2, V0)
          emitter.move(S3, ZERO)

          emitter.label("vu0bt_loop")
          emitter.sltu(T0, S3, S4)
          emitter.beqz(T0, "vu0bt_done")
          emitter.nop
          emitter.move(A0, S0)
          emitter.move(A1, S3)
          emitter.call("Citrine_ArrayGet")
          emitter.sw(V0, 20, SP) # pt_obj

          emitter.ori(A0, ZERO, 0xF020)
          emitter.ori(A1, ZERO, 3)
          emitter.ori(A2, ZERO, 1) # Tier 1 Scratch Vector3
          emitter.call("Citrine_ObjectNew")
          emitter.lw(T0, 20, SP)
          emitter.beqz(T0, "vu0bt_push")
          emitter.nop
          emitter.lw(T1, 0, T0)
          emitter.lw(T2, 4, T0)
          emitter.lw(T3, 8, T0)
          emitter.sw(T1, 0, V0)
          emitter.sw(T2, 4, V0)
          emitter.sw(T3, 8, V0)
          emitter.label("vu0bt_push")
          emitter.move(A0, S2)
          emitter.move(A1, V0)
          emitter.call("Citrine_ArrayPush")
          emitter.addiu(S3, S3, 1)
          emitter.jump("vu0bt_loop")

          emitter.label("vu0bt_done")
          emitter.move(V0, S2)
          emitter.lw(S4, 24, SP)
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_VU0BatchDot" # A0 = pts_a, A1 = pts_b -> V0 = Array(Float32)
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP)
          emitter.sw(S1, 36, SP)
          emitter.sw(S2, 32, SP)
          emitter.sw(S3, 28, SP)
          emitter.sw(S4, 24, SP)

          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.call("Citrine_ArraySize")
          emitter.move(S4, V0)
          emitter.move(A0, S4)
          emitter.call("Citrine_ArrayNew")
          emitter.move(S2, V0)
          emitter.move(S3, ZERO)

          emitter.label("vu0bd_loop")
          emitter.sltu(T0, S3, S4)
          emitter.beqz(T0, "vu0bd_done")
          emitter.nop
          emitter.move(A0, S0)
          emitter.move(A1, S3)
          emitter.call("Citrine_ArrayGet")
          emitter.sw(V0, 20, SP)
          emitter.move(A0, S1)
          emitter.move(A1, S3)
          emitter.call("Citrine_ArrayGet")
          emitter.lw(T0, 20, SP)
          emitter.move(T1, V0)
          emitter.move(A1, ZERO)
          emitter.beqz(T0, "vu0bd_push")
          emitter.nop
          emitter.beqz(T1, "vu0bd_push")
          emitter.nop
          emitter.lwc1(F1, 0, T0)
          emitter.lwc1(F2, 0, T1)
          emitter.mul_s(F0, F1, F2)
          emitter.lwc1(F3, 4, T0)
          emitter.lwc1(F4, 4, T1)
          emitter.mul_s(F3, F3, F4)
          emitter.add_s(F0, F0, F3)
          emitter.lwc1(F3, 8, T0)
          emitter.lwc1(F4, 8, T1)
          emitter.mul_s(F3, F3, F4)
          emitter.add_s(F0, F0, F3)
          emitter.mfc1(A1, F0)
          emitter.label("vu0bd_push")
          emitter.move(A0, S2)
          emitter.call("Citrine_ArrayPush")
          emitter.addiu(S3, S3, 1)
          emitter.jump("vu0bd_loop")

          emitter.label("vu0bd_done")
          emitter.move(V0, S2)
          emitter.lw(S4, 24, SP)
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_SpaceshipCmp" # A0 = a, A1 = b -> V0 = -1, 0, or +1 (lexicographical for Strings, signed for Int32)
          emitter.beq(A0, A1, "scmp_eq")
          emitter.nop
          # Check if both A0 and A1 are Strings (.rodata 0x00500008..0x00800000 with 0x8000F005 or Heap 0xF005)
          emitter.lui(T0, 0x0050)
          emitter.ori(T0, T0, 0x0008)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "scmp_int")
          emitter.nop
          emitter.sltu(T1, A1, T0)
          emitter.bnez(T1, "scmp_int")
          emitter.nop
          emitter.lui(T0, 0x0080)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "scmp_chk_a0_heap")
          emitter.nop
          emitter.andi(T1, A0, 0x3)
          emitter.bnez(T1, "scmp_int")
          emitter.nop
          emitter.lw(T2, -8, A0)
          emitter.li(T3, 0x8000F005_u32)
          emitter.bne(T2, T3, "scmp_int")
          emitter.nop
          emitter.jump("scmp_chk_a1_str")
          emitter.nop
          emitter.label("scmp_chk_a0_heap")
          emitter.andi(T1, A0, 0xF)
          emitter.bnez(T1, "scmp_int")
          emitter.nop
          emitter.lw(T2, -8, A0)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.ori(T3, ZERO, 0xF005)
          emitter.bne(T2, T3, "scmp_int")
          emitter.nop

          emitter.label("scmp_chk_a1_str")
          emitter.lui(T0, 0x0080)
          emitter.sltu(T1, A1, T0)
          emitter.beqz(T1, "scmp_chk_a1_heap")
          emitter.nop
          emitter.andi(T1, A1, 0x3)
          emitter.bnez(T1, "scmp_int")
          emitter.nop
          emitter.lw(T2, -8, A1)
          emitter.li(T3, 0x8000F005_u32)
          emitter.bne(T2, T3, "scmp_int")
          emitter.nop
          emitter.jump("scmp_str_loop")
          emitter.nop
          emitter.label("scmp_chk_a1_heap")
          emitter.andi(T1, A1, 0xF)
          emitter.bnez(T1, "scmp_int")
          emitter.nop
          emitter.lw(T2, -8, A1)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.ori(T3, ZERO, 0xF005)
          emitter.bne(T2, T3, "scmp_int")
          emitter.nop

          emitter.label("scmp_str_loop")
          emitter.lbu(T0, 0, A0)
          emitter.lbu(T1, 0, A1)
          emitter.bne(T0, T1, "scmp_str_diff")
          emitter.nop
          emitter.beqz(T0, "scmp_eq")
          emitter.nop
          emitter.addiu(A0, A0, 1)
          emitter.addiu(A1, A1, 1)
          emitter.jump("scmp_str_loop")
          emitter.nop

          emitter.label("scmp_str_diff")
          emitter.sltu(T2, T0, T1)
          emitter.bnez(T2, "scmp_lt")
          emitter.nop
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop

          emitter.label("scmp_int")
          emitter.slt(T2, A0, A1)
          emitter.bnez(T2, "scmp_lt")
          emitter.nop
          emitter.ori(V0, ZERO, 1)
          emitter.jr(RA)
          emitter.nop

          emitter.label("scmp_lt")
          emitter.li(V0, -1)
          emitter.jr(RA)
          emitter.nop

          emitter.label("scmp_eq")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_MathTan" # A0 = rad_f32 -> V0 = sin(A0) / cos(A0)
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.move(S0, A0)
          emitter.call("Citrine_MathSin")
          emitter.move(S1, V0)
          emitter.move(A0, S0)
          emitter.call("Citrine_MathCos")
          emitter.mtc1(S1, F1)
          emitter.mtc1(V0, F2)
          emitter.div_s_fpu(F0, F1, F2)
          emitter.mfc1(V0, F0)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_MathAtan2" # A0 = y_f32, A1 = x_f32 -> V0 = atan2(y, x)
          emitter.mtc1(A0, F1)   # y
          emitter.mtc1(A1, F2)   # x
          emitter.abs_s(F3, F1)
          emitter.abs_s(F4, F2)
          emitter.lui(T0, 0x3586)
          emitter.ori(T0, T0, 0x37BD) # 1e-6f epsilon guard
          emitter.mtc1(T0, F5)
          emitter.add_s(F6, F3, F4)
          emitter.c_lt_s(F6, F5)
          emitter.bc1f("atan2_nz")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("atan2_nz")
          # r = min(|x|,|y|) / max(|x|,|y|); poly = r * (0.97239411 - 0.19194795 * r^2)
          emitter.c_lt_s(F4, F3) # |x| < |y|?
          emitter.bc1t("atan2_ygtx")
          emitter.nop
          emitter.div_s_fpu(F5, F3, F4) # r = |y| / |x|
          emitter.move(T1, ZERO)
          emitter.jump("atan2_poly")
          emitter.nop
          emitter.label("atan2_ygtx")
          emitter.div_s_fpu(F5, F4, F3) # r = |x| / |y|
          emitter.ori(T1, ZERO, 1)
          emitter.label("atan2_poly")
          emitter.mul_s(F6, F5, F5) # r^2
          emitter.lui(T2, 0x3E44)
          emitter.ori(T2, T2, 0x8E8A) # 0.19194795f
          emitter.mtc1(T2, F7)
          emitter.mul_s(F7, F6, F7)
          emitter.lui(T2, 0x3F78)
          emitter.ori(T2, T2, 0xEEEA) # 0.97239411f
          emitter.mtc1(T2, F8)
          emitter.sub_s(F7, F8, F7)
          emitter.mul_s(F0, F5, F7) # atan(r)
          emitter.beqz(T1, "atan2_quad")
          emitter.nop
          emitter.lui(T2, 0x3FC9)
          emitter.ori(T2, T2, 0x0FDB) # PI/2
          emitter.mtc1(T2, F8)
          emitter.sub_s(F0, F8, F0)
          emitter.label("atan2_quad")
          emitter.bgez(A1, "atan2_sign_y") # x >= 0?
          emitter.nop
          emitter.lui(T2, 0x4049)
          emitter.ori(T2, T2, 0x0FDB) # PI
          emitter.mtc1(T2, F8)
          emitter.sub_s(F0, F8, F0)
          emitter.label("atan2_sign_y")
          emitter.bgez(A0, "atan2_done") # y >= 0?
          emitter.nop
          emitter.neg_s(F0, F0)
          emitter.label("atan2_done")
          emitter.mfc1(V0, F0)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_MathPow" # A0 = base_f32, A1 = exp_int32 -> V0 = Float32
          emitter.mtc1(A0, F1)
          emitter.lui(T0, 0x3F80) # 1.0f
          emitter.mtc1(T0, F0)
          emitter.move(T1, A1)
          emitter.move(T2, ZERO)
          emitter.bgez(T1, "mpow_loop")
          emitter.nop
          emitter.ori(T2, ZERO, 1)
          emitter.subu(T1, ZERO, T1)
          emitter.label("mpow_loop")
          emitter.blez(T1, "mpow_inv")
          emitter.nop
          emitter.andi(T3, T1, 1)
          emitter.beqz(T3, "mpow_sq")
          emitter.nop
          emitter.mul_s(F0, F0, F1)
          emitter.label("mpow_sq")
          emitter.mul_s(F1, F1, F1)
          emitter.srl(T1, T1, 1)
          emitter.jump("mpow_loop")
          emitter.nop
          emitter.label("mpow_inv")
          emitter.beqz(T2, "mpow_done")
          emitter.nop
          emitter.mtc1(T0, F2)
          emitter.div_s_fpu(F0, F2, F0)
          emitter.label("mpow_done")
          emitter.mfc1(V0, F0)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_ProcNew" # A0 = func_idx, A1 = env_ptr, A2 = arity -> V0 = proc_ptr
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)
          emitter.move(S0, A0) # func_idx
          emitter.move(S2, A2) # arity
          emitter.move(A0, A1)
          emitter.call("Citrine_PromoteScratchIfNeeded")
          emitter.move(S1, V0) # env_ptr
          emitter.ori(A0, ZERO, 16)
          emitter.call("Citrine_PointerMalloc")
          emitter.ori(T0, ZERO, 0xF025) # TypeKind::Proc
          emitter.sw(T0, -8, V0)
          emitter.sw(S0, -4, V0) # func_idx
          emitter.sw(S1, 0, V0)  # env_ptr (GC-traced via gc_trace_box!)
          emitter.sw(S2, 4, V0)  # arity
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_ProcCall" # A0 = proc_ptr, A1 = args_ptr, A2 = argc, A3 = caller_bytes -> V0 = ret
          emitter.bnez(A0, "pcall_ok")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("pcall_ok")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(FP, 24, SP)
          emitter.sw(S0, 20, SP) # proc_ptr
          emitter.sw(S1, 16, SP) # args_ptr
          emitter.sw(S2, 12, SP) # argc
          emitter.sw(S3, 8, SP)  # caller_bytes

          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.move(S2, A2)
          emitter.move(S3, A3)

          emitter.move(A0, S3)
          emitter.li(A1, 256)
          emitter.lw(T7, -4, S0) # func_idx (< 0 means C function pointer Proc with sig_idx = -1 - func_idx)
          emitter.bltz(T7, "pcall_c_fn")
          emitter.nop
          emitter.andi(T8, T7, MM::OVERLAY_FN_TAG_BIT.to_i32)
          emitter.beqz(T8, "pcall_host_fb")
          emitter.nop
          emitter.lui(T8, (MM::OVERLAY_META_ADDR >> 16).to_i32)
          emitter.lw(T9, 0x00, T8)
          emitter.li(T6, MM::OVERLAY_HDR_MAGIC)
          emitter.bne(T9, T6, "pcall_dead_ovl")
          emitter.nop
          emitter.lw(T9, 0x04, T8)
          emitter.beqz(T9, "pcall_dead_ovl")
          emitter.nop
          emitter.lw(T8, 0x30, T8) # ovl_frame_bytes
          emitter.andi(T9, T7, 0x7FFF)
          emitter.sll(T9, T9, 2)
          emitter.addu(T8, T8, T9)
          emitter.lw(A1, 0, T8)
          emitter.j("pcall_fb_sz")
          emitter.nop

          emitter.label("pcall_host_fb")
          emitter.la(T8, "citrine_func_frame_bytes")
          emitter.sll(T9, T7, 2)
          emitter.addu(T8, T8, T9)
          emitter.lw(A1, 0, T8)
          emitter.label("pcall_fb_sz")
          emitter.call("Citrine_FrameAdvance") # V1 = new callee $fp

          emitter.move(T0, ZERO)
          emitter.move(T1, S1)
          emitter.move(T2, V1)
          emitter.label("pcall_arg_loop")
          emitter.sltu(T3, T0, S2)
          emitter.beqz(T3, "pcall_args_done")
          emitter.nop
          emitter.lw(T4, 0, T1)
          emitter.sw(T4, 0, T2)
          emitter.addiu(T1, T1, 4)
          emitter.addiu(T2, T2, 4)
          emitter.addiu(T0, T0, 1)
          emitter.jump("pcall_arg_loop")
          emitter.nop

          emitter.label("pcall_args_done")
          emitter.lw(T5, 0, S0) # env_ptr
          emitter.beqz(T5, "pcall_invoke")
          emitter.nop
          emitter.lw(T6, 4, S0) # arity
          emitter.sll(T6, T6, 2)
          emitter.addu(T6, V1, T6)
          emitter.sw(T5, 0, T6) # pass env_ptr as hidden trailing arg at slot[arity]

          emitter.label("pcall_invoke")
          emitter.lw(T7, -4, S0) # func_idx
          emitter.andi(T8, T7, MM::OVERLAY_FN_TAG_BIT.to_i32)
          emitter.beqz(T8, "pcall_host_inv")
          emitter.nop
          emitter.lui(T8, (MM::OVERLAY_META_ADDR >> 16).to_i32)
          emitter.lw(T8, 0x2C, T8) # ovl_func_table
          emitter.andi(T7, T7, 0x7FFF)
          emitter.sll(T7, T7, 3)
          emitter.addu(T9, T8, T7)
          emitter.j("pcall_do_jalr")
          emitter.nop

          emitter.label("pcall_host_inv")
          emitter.sll(T7, T7, 3)
          emitter.la(T8, "citrine_func_table")
          emitter.addu(T9, T8, T7)
          emitter.label("pcall_do_jalr")
          emitter.move(FP, V1)
          emitter.jalr(T9)
          emitter.nop

          emitter.lw(FP, 24, SP)
          emitter.lw(A0, 8, SP) # caller_bytes
          emitter.call("Citrine_FrameRetreat")
          emitter.j("pcall_ret")
          emitter.nop

          emitter.label("pcall_dead_ovl")
          emitter.move(V0, ZERO)
          emitter.j("pcall_ret")
          emitter.nop

          emitter.label("pcall_c_fn")
          emitter.nor(A0, T7, ZERO) # sig_idx = ~func_idx = -1 - func_idx
          emitter.lw(A1, 0, S0)     # raw C function pointer stored in env_ptr slot
          emitter.move(A2, S1)      # args_ptr
          emitter.move(A3, S2)      # argc
          emitter.call("cabi_dispatch_c_proc")
          emitter.lw(FP, 24, SP)

          emitter.label("pcall_ret")
          emitter.lw(S3, 8, SP)
          emitter.lw(S2, 12, SP)
          emitter.lw(S1, 16, SP)
          emitter.lw(S0, 20, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_ExcPush" # A0 = handler_pc (leaf: preserves caller SP and FP!)
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x70, T0) # exc_depth
          emitter.sltiu(T2, T1, 16)
          emitter.beqz(T2, "exc_push_ovf")
          emitter.nop
          emitter.sll(T2, T1, 5) # depth * 32
          emitter.ori(T3, T0, 0x3C00)
          emitter.addu(T3, T3, T2)
          emitter.sw(A0, 0, T3) # handler_pc
          emitter.sw(SP, 4, T3) # saved_sp (caller frame SP!)
          emitter.sw(FP, 8, T3) # saved_fp (caller frame FP!)
          emitter.lw(T4, 0x84, T0)
          emitter.sw(T4, 12, T3) # saved_fiber_idx
          emitter.lw(T4, 0x6C, T0)
          emitter.sw(T4, 16, T3) # saved_active_spram_end
          emitter.lw(T4, 0xA4, T0)
          emitter.sw(T4, 20, T3) # saved_overflow_top
          emitter.sw(S0, 24, T3) # saved_s0
          emitter.sw(S1, 28, T3) # saved_s1
          # Save $s2..$s7 into GC-scanned .bss bank (0x002AC000 + depth * 24)
          emitter.sll(T4, T1, 4)
          emitter.sll(T5, T1, 3)
          emitter.addu(T4, T4, T5)
          emitter.lui(T5, 0x002A)
          emitter.ori(T5, T5, 0xC000)
          emitter.addu(T5, T5, T4)
          emitter.sw(S2, 0, T5)
          emitter.sw(S3, 4, T5)
          emitter.sw(S4, 8, T5)
          emitter.sw(S5, 12, T5)
          emitter.sw(S6, 16, T5)
          emitter.sw(S7, 20, T5)
          emitter.addiu(T1, T1, 1)
          emitter.sw(T1, 0x70, T0)
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop

          emitter.label("exc_push_ovf")
          emitter.jump("exc_after_ovf_msg")
          emitter.nop
          emitter.label("exc_ovf_msg")
          emitter.emit_string("Exception Handler Stack Overflow (> 16 nested rescues)\n")
          emitter.label("exc_after_ovf_msg")
          emitter.la(A0, "exc_ovf_msg")
          emitter.jump("citrine_vm_panic")
          emitter.nop
        when "Citrine_ExcPop"
          emitter.lui(T0, 0x7000)
          emitter.lw(T1, 0x70, T0)
          emitter.blez(T1, "exc_pop_done")
          emitter.nop
          emitter.addiu(T1, T1, -1)
          emitter.sw(T1, 0x70, T0)
          emitter.label("exc_pop_done")
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_ExcRaise" # A0 = exc_obj -> unwinds to top same-fiber handler or panics!
          emitter.lui(T0, 0x7000)
          emitter.sw(A0, 0x74, T0) # exc_current_obj = exc_obj
          emitter.lw(T1, 0x70, T0) # exc_depth
          emitter.lw(T4, 0x84, T0) # current_fiber_idx
          emitter.label("exc_raise_scan")
          emitter.addiu(T1, T1, -1)
          emitter.bltz(T1, "exc_unhandled")
          emitter.nop
          emitter.sll(T2, T1, 5)
          emitter.ori(T3, T0, 0x3C00)
          emitter.addu(T3, T3, T2)
          emitter.lw(T5, 12, T3) # saved_fiber_idx
          emitter.bne(T5, T4, "exc_raise_scan")
          emitter.nop
          # Found matching handler frame!
          emitter.sw(T1, 0x70, T0) # pop handler frame
          emitter.lw(T6, 16, T3)
          emitter.sw(T6, 0x6C, T0) # restore active_spram_end
          emitter.lw(T6, 20, T3)
          emitter.sw(T6, 0xA4, T0) # restore overflow_top
          emitter.lw(SP, 4, T3)    # restore caller SP (with RA at 28(SP) intact!)
          emitter.lw(FP, 8, T3)    # restore caller FP
          emitter.lw(S0, 24, T3)
          emitter.lw(S1, 28, T3)
          emitter.sll(T4, T1, 4)
          emitter.sll(T5, T1, 3)
          emitter.addu(T4, T4, T5)
          emitter.lui(T5, 0x002A)
          emitter.ori(T5, T5, 0xC000)
          emitter.addu(T5, T5, T4)
          emitter.lw(S2, 0, T5)
          emitter.lw(S3, 4, T5)
          emitter.lw(S4, 8, T5)
          emitter.lw(S5, 12, T5)
          emitter.lw(S6, 16, T5)
          emitter.lw(S7, 20, T5)
          emitter.lw(T9, 0, T3) # handler_pc
          emitter.jr(T9)
          emitter.nop

          emitter.label("exc_unhandled")
          emitter.beqz(A0, "exc_panic_call")
          emitter.nop
          emitter.lui(T2, 0x00A0)
          emitter.sltu(T3, A0, T2)
          emitter.bnez(T3, "exc_panic_call")
          emitter.nop
          emitter.lui(T2, 0x01C0)
          emitter.sltu(T3, A0, T2)
          emitter.beqz(T3, "exc_panic_call")
          emitter.nop
          emitter.andi(T3, A0, 0xF)
          emitter.bnez(T3, "exc_panic_call")
          emitter.nop
          emitter.lw(T2, -8, A0)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.ori(T3, ZERO, 0xF000)
          emitter.sltu(T3, T2, T3)
          emitter.beqz(T3, "exc_panic_call")
          emitter.nop
          emitter.lw(T2, 0, A0) # @message
          emitter.beqz(T2, "exc_panic_call")
          emitter.nop
          emitter.move(A0, T2)
          emitter.label("exc_panic_call")
          emitter.jump("citrine_vm_panic")
          emitter.nop
        else
          return false
        end
        true
      end
    end
  end
end
