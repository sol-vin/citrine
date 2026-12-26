module Citrine
  module ISO
    class RuntimeSubroutines
      # Array descriptor layout (16 bytes on heap, tagged with class_id = 0xF006):
      #   0(arr): size (Int32)
      #   4(arr): capacity (Int32)
      #   8(arr): data_ptr (UInt32 -> heap block of capacity * 4 bytes)
      #  12(arr): elem_flags (UInt32)
      def self.emit_collections_stub(sname : String, emitter : MipsEmitter, profile : ProgramProfile?) : Bool
        case sname
        when "Citrine_ArrayNew" # A0 = initial capacity -> V0 = arr_ptr
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)

          emitter.ori(T1, ZERO, 16)
          emitter.sltu(T2, A0, T1)
          emitter.beqz(T2, "arr_cap_ok")
          emitter.nop
          emitter.move(A0, T1)
          emitter.label("arr_cap_ok")
          emitter.move(S0, A0) # S0 = capacity

          # 1. Allocate 16-byte Array descriptor
          emitter.ori(A0, ZERO, 16)
          emitter.call("Citrine_PointerMalloc")
          emitter.move(S1, V0)
          emitter.ori(T0, ZERO, 0xF006) # TypeKind::Array
          emitter.sw(T0, -8, S1)

          # 2. Allocate backing data buffer (capacity * 4 bytes, atomic leaf — elements traced by gc_trace_array!)
          emitter.sll(A0, S0, 2)
          emitter.call("Citrine_PointerMallocAtomic")

          emitter.sw(ZERO, 0, S1) # size = 0
          emitter.sw(S0, 4, S1)   # capacity = S0
          emitter.sw(V0, 8, S1)   # data_ptr = V0
          emitter.sw(ZERO, 12, S1)

          emitter.move(V0, S1)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_StaticArrayNew" # A0 = size, A1 = def_val -> V0 = arr_ptr
          emitter.addiu(SP, SP, -40)
          emitter.sw(RA, 36, SP)
          emitter.sw(S0, 32, SP)
          emitter.sw(S1, 28, SP)
          emitter.sw(S2, 24, SP)
          emitter.sw(S3, 20, SP)
          emitter.sw(S4, 16, SP)

          emitter.bgtz(A0, "sarr_sz_ok")
          emitter.nop
          emitter.ori(A0, ZERO, 1)
          emitter.label("sarr_sz_ok")
          emitter.move(S0, A0) # size
          emitter.move(S2, A1) # raw def_val (promoted per slot if Scratch struct so slots never alias!)

          emitter.ori(A0, ZERO, 16)
          emitter.call("Citrine_PointerMalloc")
          emitter.move(S1, V0)
          emitter.ori(T0, ZERO, 0xF007) # TypeKind::StaticArray
          emitter.sw(T0, -8, S1)

          emitter.sll(A0, S0, 2)
          emitter.call("Citrine_PointerMallocAtomic")
          emitter.move(S4, V0)

          emitter.sw(S0, 0, S1) # size = S0
          emitter.sw(S0, 4, S1) # capacity = S0
          emitter.sw(S4, 8, S1) # data_ptr = S4

          emitter.move(S3, ZERO)
          emitter.label("sarr_fill_loop")
          emitter.sltu(T4, S3, S0)
          emitter.beqz(T4, "sarr_fill_done")
          emitter.nop
          emitter.move(A0, S2)
          emitter.call("Citrine_PromoteScratchIfNeeded")
          emitter.sll(T5, S3, 2)
          emitter.addu(T5, S4, T5)
          emitter.sw(V0, 0, T5)
          emitter.addiu(S3, S3, 1)
          emitter.jump("sarr_fill_loop")
          emitter.nop

          emitter.label("sarr_fill_done")
          emitter.move(V0, S1)
          emitter.lw(S4, 16, SP)
          emitter.lw(S3, 20, SP)
          emitter.lw(S2, 24, SP)
          emitter.lw(S1, 28, SP)
          emitter.lw(S0, 32, SP)
          emitter.lw(RA, 36, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 40)
        when "Citrine_ArrayPush" # A0 = arr_ptr, A1 = val -> V0 = arr_ptr
          emitter.bnez(A0, "arr_push_nonnull")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop

          emitter.label("arr_push_nonnull")
          # Check if A1 is a dynamic Tier-1 Scratch struct needing promotion onto Managed Heap
          emitter.lui(T1, 0x0048)
          emitter.sltu(T1, A1, T1)
          emitter.beqz(T1, "arr_push_chk_cap")
          emitter.nop
          emitter.lui(T1, 0x0040)
          emitter.sltu(T1, A1, T1)
          emitter.bnez(T1, "arr_push_chk_cap")
          emitter.nop
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.move(S0, A0)
          emitter.move(A0, A1)
          emitter.call("Citrine_PromoteScratchIfNeeded")
          emitter.move(A1, V0)
          emitter.move(A0, S0)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.addiu(SP, SP, 32)

          emitter.label("arr_push_chk_cap")
          emitter.lw(T0, 0, A0) # size
          emitter.lw(T2, 4, A0) # capacity
          emitter.sltu(T3, T0, T2)
          emitter.bnez(T3, "arr_push_fast")
          emitter.nop

          # Slow path: dynamically double backing buffer capacity!
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.sw(S2, 16, SP)
          emitter.move(S0, A0)   # arr_ptr
          emitter.move(S1, A1)   # val
          emitter.sll(S2, T2, 1) # new_cap = cap * 2
          emitter.bgtz(S2, "arr_grow_cap_ok")
          emitter.nop
          emitter.ori(S2, ZERO, 16)
          emitter.label("arr_grow_cap_ok")

          emitter.sll(A0, S2, 2)
          emitter.call("Citrine_PointerMallocAtomic")
          # V0 = new_data_ptr; copy old elements
          emitter.lw(T0, 0, S0) # size
          emitter.lw(T4, 8, S0) # old_data_ptr
          emitter.move(T5, V0)
          emitter.move(T6, T4)
          emitter.move(T7, T0)
          emitter.label("arr_grow_copy")
          emitter.blez(T7, "arr_grow_copied")
          emitter.nop
          emitter.lw(T8, 0, T6)
          emitter.sw(T8, 0, T5)
          emitter.addiu(T6, T6, 4)
          emitter.addiu(T5, T5, 4)
          emitter.addiu(T7, T7, -1)
          emitter.jump("arr_grow_copy")
          emitter.nop

          emitter.label("arr_grow_copied")
          emitter.sw(S2, 4, S0) # arr->capacity = new_cap
          emitter.sw(V0, 8, S0) # arr->data_ptr = new_data_ptr
          # Free old backing buffer into size-aware free list
          emitter.move(A0, T4)
          emitter.call("Citrine_PointerFree")

          emitter.move(A0, S0)
          emitter.move(A1, S1)
          emitter.lw(T0, 0, A0)
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.addiu(SP, SP, 32)

          emitter.label("arr_push_fast")
          emitter.lw(T4, 8, A0)  # data_ptr
          emitter.sll(T1, T0, 2) # size * 4
          emitter.addu(T1, T4, T1)
          emitter.sw(A1, 0, T1)
          emitter.addiu(T0, T0, 1)
          emitter.sw(T0, 0, A0)
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_ArrayPop" # A0 = arr_ptr
          emitter.bnez(A0, "arr_pop_ok")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("arr_pop_ok")
          emitter.lw(T0, 0, A0)
          emitter.bgtz(T0, "arr_pop_has_items")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("arr_pop_has_items")
          emitter.addiu(T0, T0, -1)
          emitter.sw(T0, 0, A0)
          emitter.lw(T4, 8, A0)
          emitter.sll(T1, T0, 2)
          emitter.addu(T1, T4, T1)
          emitter.lw(V0, 0, T1)
          emitter.sw(ZERO, 0, T1) # clear popped slot so GC never retains dead refs
          emitter.jr(RA)
          emitter.nop
        when "Citrine_ArrayClear" # A0 = arr_or_hash_ptr
          emitter.beqz(A0, "arr_clr_ret")
          emitter.nop
          emitter.lw(T0, -8, A0)
          emitter.andi(T0, T0, 0xFFFF)
          emitter.ori(T1, ZERO, 0xF024)
          emitter.beq(T0, T1, "arr_clr_hash")
          emitter.nop
          emitter.lw(T2, 0, A0) # size
          emitter.sw(ZERO, 0, A0)
          emitter.lw(T3, 8, A0) # data_ptr
          emitter.beqz(T3, "arr_clr_ret")
          emitter.nop
          emitter.label("arr_clr_zero_arr")
          emitter.blez(T2, "arr_clr_ret")
          emitter.nop
          emitter.sw(ZERO, 0, T3)
          emitter.addiu(T3, T3, 4)
          emitter.addiu(T2, T2, -1)
          emitter.jump("arr_clr_zero_arr")
          emitter.nop
          emitter.label("arr_clr_hash")
          emitter.sw(ZERO, 0, A0)  # size = 0
          emitter.sw(ZERO, 12, A0) # used_slots = 0
          emitter.lw(T2, 4, A0)    # cap
          emitter.sll(T2, T2, 2)   # cap * 4 words
          emitter.lw(T3, 8, A0)    # entries_ptr
          emitter.beqz(T3, "arr_clr_ret")
          emitter.nop
          emitter.label("arr_clr_zero_hash")
          emitter.blez(T2, "arr_clr_ret")
          emitter.nop
          emitter.sw(ZERO, 0, T3)
          emitter.addiu(T3, T3, 4)
          emitter.addiu(T2, T2, -1)
          emitter.jump("arr_clr_zero_hash")
          emitter.nop
          emitter.label("arr_clr_ret")
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_ArrayGet" # A0 = arr_ptr, A1 = index
          emitter.bnez(A0, "arr_get_ok")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("arr_get_ok")
          emitter.lw(T1, 0, A0) # size
          emitter.bgez(A1, "arr_get_check_bounds")
          emitter.nop
          emitter.addu(A1, A1, T1)
          emitter.label("arr_get_check_bounds")
          emitter.sltu(T2, A1, T1) # unsigned check catches < 0 and >= size!
          emitter.bnez(T2, "arr_get_in_bounds")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("arr_get_in_bounds")
          emitter.lw(T4, 8, A0)
          emitter.sll(T0, A1, 2)
          emitter.addu(T0, T4, T0)
          emitter.lw(V0, 0, T0)
          # Value-semantic struct retrieval: if element is a heap-promoted FLAG_IS_STRUCT chunk,
          # return a Tier-1 Scratch copy (0 heap bytes!) so callers cannot mutate the array slot in-place
          # and every heap struct slot remains uniquely owned for zero-alloc ArraySet updates!
          emitter.andi(T1, V0, 0xF)
          emitter.bnez(T1, "arr_get_ret")
          emitter.nop
          emitter.lui(T1, (HEAP_BASE >> 16).to_i32)
          emitter.ori(T1, T1, 16)
          emitter.sltu(T1, V0, T1)
          emitter.bnez(T1, "arr_get_ret")
          emitter.nop
          emitter.lui(T1, (HEAP_LIMIT >> 16).to_i32)
          emitter.sltu(T1, V0, T1)
          emitter.beqz(T1, "arr_get_ret")
          emitter.nop
          emitter.lw(T1, -16, V0)
          emitter.li(T2, MAGIC_ALIVE)
          emitter.bne(T1, T2, "arr_get_ret")
          emitter.nop
          emitter.lw(T1, -8, V0)
          emitter.lui(T2, 0x2000) # FLAG_IS_STRUCT
          emitter.and_(T1, T1, T2)
          emitter.beqz(T1, "arr_get_ret")
          emitter.nop
          emitter.move(A0, V0)
          emitter.jump("Citrine_StructCopy")
          emitter.nop
          emitter.label("arr_get_ret")
          emitter.jr(RA)
          emitter.nop
        when "Citrine_ArraySet" # A0 = arr_ptr, A1 = index, A2 = val
          emitter.bnez(A0, "arr_set_ok")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("arr_set_ok")
          emitter.lw(T1, 0, A0) # size
          emitter.bgez(A1, "arr_set_check_cap")
          emitter.nop
          emitter.addu(A1, A1, T1)
          emitter.label("arr_set_check_cap")
          emitter.bltz(A1, "arr_set_ret_val")
          emitter.nop
          emitter.lw(T2, 4, A0) # capacity
          emitter.sltu(T3, A1, T2)
          emitter.beqz(T3, "arr_set_ret_val")
          emitter.nop

          # Check if A2 is a Tier-1 Scratch struct (0x00400000 <= A2 < 0x00480000)
          emitter.lui(T3, 0x0048)
          emitter.sltu(T3, A2, T3)
          emitter.beqz(T3, "arr_set_write_slot")
          emitter.nop
          emitter.lui(T3, 0x0040)
          emitter.sltu(T3, A2, T3)
          emitter.bnez(T3, "arr_set_write_slot")
          emitter.nop

          # Zero-allocation in-place reuse fast-path: if overwriting an existing (A1 < size) live heap
          # FLAG_IS_STRUCT slot of equal payload_bytes, copy promoted fields in-place without allocating!
          emitter.sltu(T3, A1, T1)
          emitter.beqz(T3, "arr_set_prom_new")
          emitter.nop
          emitter.andi(T3, A2, 0xF)
          emitter.bnez(T3, "arr_set_prom_new")
          emitter.nop
          emitter.lw(T3, -16, A2)
          emitter.li(T4, MAGIC_ALIVE)
          emitter.bne(T3, T4, "arr_set_prom_new")
          emitter.nop
          emitter.lw(T4, 8, A0) # data_ptr
          emitter.sll(T0, A1, 2)
          emitter.addu(T0, T4, T0)
          emitter.lw(T5, 0, T0) # old_elem
          emitter.andi(T3, T5, 0xF)
          emitter.bnez(T3, "arr_set_prom_new")
          emitter.nop
          emitter.lui(T3, (HEAP_BASE >> 16).to_i32)
          emitter.ori(T3, T3, 16)
          emitter.sltu(T3, T5, T3)
          emitter.bnez(T3, "arr_set_prom_new")
          emitter.nop
          emitter.lui(T3, (HEAP_LIMIT >> 16).to_i32)
          emitter.sltu(T3, T5, T3)
          emitter.beqz(T3, "arr_set_prom_new")
          emitter.nop
          emitter.lw(T3, -16, T5)
          emitter.li(T4, MAGIC_ALIVE)
          emitter.bne(T3, T4, "arr_set_prom_new")
          emitter.nop
          emitter.lw(T3, -8, T5)
          emitter.lui(T4, 0x2000) # FLAG_IS_STRUCT
          emitter.and_(T3, T3, T4)
          emitter.beqz(T3, "arr_set_prom_new")
          emitter.nop
          emitter.lw(T6, -12, A2) # new payload_bytes
          emitter.lw(T7, -12, T5) # old payload_bytes
          emitter.bne(T6, T7, "arr_set_prom_new")
          emitter.nop

          # Copy header tag/field_count & fields in-place (0 heap bytes!)
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP) # src (Scratch)
          emitter.sw(S1, 20, SP) # dst (existing Heap struct slot)
          emitter.sw(S2, 16, SP) # byte offset
          emitter.move(S0, A2)
          emitter.move(S1, T5)
          emitter.lw(T3, -8, S0)
          emitter.andi(T3, T3, 0xFFFF)
          emitter.lui(T4, 0x2000)
          emitter.or_(T3, T3, T4)
          emitter.sw(T3, -8, S1)
          emitter.lw(T3, -4, S0)
          emitter.sw(T3, -4, S1)
          emitter.move(S2, ZERO)
          emitter.label("arr_set_inp_loop")
          emitter.lw(T6, -12, S0)
          emitter.sltu(T3, S2, T6)
          emitter.beqz(T3, "arr_set_inp_done")
          emitter.nop
          emitter.addu(T4, S0, S2)
          emitter.lw(A0, 0, T4)
          emitter.call("Citrine_PromoteScratchIfNeeded")
          emitter.addu(T4, S1, S2)
          emitter.sw(V0, 0, T4)
          emitter.addiu(S2, S2, 4)
          emitter.jump("arr_set_inp_loop")
          emitter.nop
          emitter.label("arr_set_inp_done")
          emitter.move(V0, S1)
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)

          emitter.label("arr_set_prom_new")
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)
          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.move(A0, A2)
          emitter.call("Citrine_PromoteScratchIfNeeded")
          emitter.move(A2, V0)
          emitter.move(A1, S1)
          emitter.move(A0, S0)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.addiu(SP, SP, 32)
          emitter.lw(T1, 0, A0)

          emitter.label("arr_set_write_slot")
          emitter.sltu(T3, A1, T1)
          emitter.bnez(T3, "arr_set_store")
          emitter.nop
          emitter.addiu(T1, A1, 1)
          emitter.sw(T1, 0, A0)
          emitter.label("arr_set_store")
          emitter.lw(T4, 8, A0)
          emitter.sll(T0, A1, 2)
          emitter.addu(T0, T4, T0)
          emitter.sw(A2, 0, T0)
          emitter.label("arr_set_ret_val")
          emitter.move(V0, A2)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_ArraySize" # A0 = arr_or_str
          emitter.bnez(A0, "arr_sz_non_zero")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop

          emitter.label("arr_sz_non_zero")
          # Exact discrimination: Heap Array/StaticArray/Hash/Slice vs String
          emitter.lui(T0, 0x00A0)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "arr_sz_strlen")
          emitter.nop
          emitter.lui(T0, 0x01C0)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "arr_sz_strlen")
          emitter.nop
          emitter.andi(T1, A0, 0xF)
          emitter.bnez(T1, "arr_sz_strlen")
          emitter.nop
          emitter.lw(T2, -8, A0)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.ori(T3, ZERO, 0xF006)
          emitter.beq(T2, T3, "arr_sz_hdr0")
          emitter.ori(T3, ZERO, 0xF007)
          emitter.beq(T2, T3, "arr_sz_hdr0")
          emitter.ori(T3, ZERO, 0xF024) # Hash
          emitter.beq(T2, T3, "arr_sz_hdr0")
          emitter.ori(T3, ZERO, 0xF026) # Slice (size at +4)
          emitter.beq(T2, T3, "arr_sz_slice")
          emitter.nop
          emitter.jump("arr_sz_strlen")
          emitter.nop

          emitter.label("arr_sz_slice")
          emitter.lw(V0, 4, A0)
          emitter.jr(RA)
          emitter.nop

          emitter.label("arr_sz_hdr0")
          emitter.lw(V0, 0, A0)
          emitter.jr(RA)
          emitter.nop

          emitter.label("arr_sz_strlen")
          emitter.move(T0, A0)
          emitter.move(V0, ZERO)
          emitter.label("arr_sz_str_loop")
          emitter.lbu(T1, 0, T0)
          emitter.beqz(T1, "arr_sz_str_done")
          emitter.nop
          emitter.addiu(V0, V0, 1)
          emitter.addiu(T0, T0, 1)
          emitter.jump("arr_sz_str_loop")
          emitter.nop
          emitter.label("arr_sz_str_done")
          emitter.jr(RA)
          emitter.nop
        when "Citrine_ArrayDeleteAt" # A0 = arr_ptr, A1 = idx -> V0 = deleted_val (0 if out of bounds)
          emitter.bnez(A0, "arr_del_ok")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("arr_del_ok")
          emitter.lw(T1, 0, A0) # size
          emitter.bgez(A1, "arr_del_chk")
          emitter.nop
          emitter.addu(A1, A1, T1)
          emitter.label("arr_del_chk")
          emitter.sltu(T2, A1, T1)
          emitter.bnez(T2, "arr_del_in")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("arr_del_in")
          emitter.lw(T4, 8, A0) # data_ptr
          emitter.sll(T0, A1, 2)
          emitter.addu(T0, T4, T0)
          emitter.lw(V0, 0, T0) # deleted item
          emitter.addiu(T1, T1, -1)
          emitter.sw(T1, 0, A0) # size -= 1
          emitter.move(T5, A1)
          emitter.label("arr_del_shift")
          emitter.sltu(T6, T5, T1)
          emitter.beqz(T6, "arr_del_done")
          emitter.nop
          emitter.lw(T7, 4, T0)
          emitter.sw(T7, 0, T0)
          emitter.addiu(T0, T0, 4)
          emitter.addiu(T5, T5, 1)
          emitter.jump("arr_del_shift")
          emitter.nop
          emitter.label("arr_del_done")
          emitter.sw(ZERO, 0, T0)
          emitter.jr(RA)
          emitter.nop
        when "Citrine_ArraySort" # A0 = arr_ptr -> V0 = arr_ptr (in-place Shellsort using Citrine_SpaceshipCmp)
          emitter.bnez(A0, "asrt_ok")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("asrt_ok")
          emitter.lw(T0, 0, A0) # size
          emitter.sltiu(T1, T0, 2)
          emitter.beqz(T1, "asrt_run")
          emitter.nop
          emitter.move(V0, A0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("asrt_run")
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # arr_ptr
          emitter.sw(S1, 36, SP) # data_ptr
          emitter.sw(S2, 32, SP) # size
          emitter.sw(S3, 28, SP) # gap
          emitter.sw(S4, 24, SP) # i
          emitter.sw(S5, 20, SP) # j
          emitter.sw(S6, 16, SP) # temp

          emitter.move(S0, A0)
          emitter.lw(S1, 8, A0)
          emitter.move(S2, T0)
          emitter.srl(S3, S2, 1) # gap = size / 2

          emitter.label("asrt_gap_loop")
          emitter.blez(S3, "asrt_done")
          emitter.nop
          emitter.move(S4, S3) # i = gap
          emitter.label("asrt_i_loop")
          emitter.sltu(T0, S4, S2)
          emitter.beqz(T0, "asrt_next_gap")
          emitter.nop
          emitter.sll(T1, S4, 2)
          emitter.addu(T1, S1, T1)
          emitter.lw(S6, 0, T1) # temp = data[i]
          emitter.move(S5, S4)  # j = i

          emitter.label("asrt_j_loop")
          emitter.sltu(T0, S5, S3) # j < gap?
          emitter.bnez(T0, "asrt_place")
          emitter.nop
          emitter.subu(T2, S5, S3) # j - gap
          emitter.sll(T2, T2, 2)
          emitter.addu(T2, S1, T2)
          emitter.lw(A0, 0, T2) # data[j - gap]
          emitter.move(A1, S6)  # temp
          emitter.call("Citrine_SpaceshipCmp")
          emitter.blez(V0, "asrt_place") # data[j - gap] <= temp -> stop
          emitter.nop
          emitter.subu(T2, S5, S3)
          emitter.sll(T2, T2, 2)
          emitter.addu(T2, S1, T2)
          emitter.lw(T3, 0, T2)
          emitter.sll(T4, S5, 2)
          emitter.addu(T4, S1, T4)
          emitter.sw(T3, 0, T4) # data[j] = data[j - gap]
          emitter.subu(S5, S5, S3)
          emitter.jump("asrt_j_loop")
          emitter.nop

          emitter.label("asrt_place")
          emitter.sll(T4, S5, 2)
          emitter.addu(T4, S1, T4)
          emitter.sw(S6, 0, T4)
          emitter.addiu(S4, S4, 1)
          emitter.jump("asrt_i_loop")
          emitter.nop

          emitter.label("asrt_next_gap")
          emitter.srl(S3, S3, 1)
          emitter.jump("asrt_gap_loop")
          emitter.nop

          emitter.label("asrt_done")
          emitter.move(V0, S0)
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
        when "Citrine_HashNew" # A0 = initial_cap -> V0 = hash_ptr (0:size, 4:cap, 8:entries_ptr, 12:used_slots)
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP)
          emitter.sw(S1, 20, SP)

          # Round capacity up to power of 2 >= 16
          emitter.ori(S0, ZERO, 16)
          emitter.label("hnew_pow2")
          emitter.sltu(T0, S0, A0)
          emitter.beqz(T0, "hnew_cap_ok")
          emitter.nop
          emitter.sll(S0, S0, 1)
          emitter.jump("hnew_pow2")
          emitter.nop
          emitter.label("hnew_cap_ok")

          emitter.ori(A0, ZERO, 16)
          emitter.call("Citrine_PointerMalloc")
          emitter.move(S1, V0)
          emitter.ori(T0, ZERO, 0xF024) # TypeKind::Hash
          emitter.sw(T0, -8, S1)

          emitter.sll(A0, S0, 4) # capacity * 16 bytes
          emitter.call("Citrine_PointerMallocAtomic")

          emitter.sw(ZERO, 0, S1) # size = 0
          emitter.sw(S0, 4, S1)   # capacity
          emitter.sw(V0, 8, S1)   # entries_ptr
          emitter.sw(ZERO, 12, S1)

          emitter.move(V0, S1)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)

          # Internal Leaf Helper: citrine_hash_compute(A0 = key) -> V0 = u32_hash
          emitter.label("citrine_hash_compute")
          emitter.lui(T0, 0x0050)
          emitter.ori(T0, T0, 0x0008)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "hcmp_scalar")
          emitter.nop
          emitter.lui(T0, 0x0080)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "hcmp_chk_heap")
          emitter.nop
          emitter.andi(T1, A0, 0x3)
          emitter.bnez(T1, "hcmp_scalar")
          emitter.nop
          emitter.lw(T2, -8, A0)
          emitter.li(T3, 0x8000F005_u32)
          emitter.beq(T2, T3, "hcmp_str")
          emitter.nop
          emitter.jump("hcmp_scalar")
          emitter.nop
          emitter.label("hcmp_chk_heap")
          emitter.lui(T0, 0x00A0)
          emitter.sltu(T1, A0, T0)
          emitter.bnez(T1, "hcmp_scalar")
          emitter.nop
          emitter.lui(T0, 0x01C0)
          emitter.sltu(T1, A0, T0)
          emitter.beqz(T1, "hcmp_scalar")
          emitter.nop
          emitter.andi(T1, A0, 0xF)
          emitter.bnez(T1, "hcmp_scalar")
          emitter.nop
          emitter.lw(T2, -8, A0)
          emitter.andi(T2, T2, 0xFFFF)
          emitter.ori(T3, ZERO, 0xF005)
          emitter.beq(T2, T3, "hcmp_str")
          emitter.nop

          emitter.label("hcmp_scalar")
          emitter.move(V0, A0)
          emitter.srl(T1, V0, 16)
          emitter.xor_(V0, V0, T1)
          emitter.lui(T2, 0x85EB)
          emitter.ori(T2, T2, 0xCA6B)
          emitter.multu(V0, T2)
          emitter.mflo(V0)
          emitter.srl(T1, V0, 13)
          emitter.xor_(V0, V0, T1)
          emitter.jr(RA)
          emitter.nop

          emitter.label("hcmp_str")
          emitter.lui(V0, 0x811C)
          emitter.ori(V0, V0, 0x9DC5) # FNV-1a offset basis
          emitter.lui(T3, 0x0100)
          emitter.ori(T3, T3, 0x0193) # FNV-1a prime
          emitter.move(T1, A0)
          emitter.label("hcmp_str_loop")
          emitter.lbu(T2, 0, T1)
          emitter.beqz(T2, "hcmp_str_done")
          emitter.nop
          emitter.xor_(V0, V0, T2)
          emitter.multu(V0, T3)
          emitter.mflo(V0)
          emitter.addiu(T1, T1, 1)
          emitter.jump("hcmp_str_loop")
          emitter.nop
          emitter.label("hcmp_str_done")
          emitter.jr(RA)
          emitter.nop
        when "Citrine_HashSet" # A0 = h, A1 = key, A2 = val -> V0 = val
          emitter.bnez(A0, "hset_ok")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("hset_ok")
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # h
          emitter.sw(S1, 36, SP) # key
          emitter.sw(S2, 32, SP) # val
          emitter.sw(S3, 28, SP) # hash
          emitter.sw(S4, 24, SP) # mask / old_cap
          emitter.sw(S5, 20, SP) # idx / old_entries
          emitter.sw(S6, 16, SP) # first_tomb / iter

          emitter.move(S0, A0)
          emitter.move(S2, A2)
          emitter.move(A0, A1)
          emitter.call("Citrine_PromoteScratchIfNeeded")
          emitter.move(S1, V0)
          emitter.move(A0, S2)
          emitter.call("Citrine_PromoteScratchIfNeeded")
          emitter.move(S2, V0)

          emitter.move(A0, S1)
          emitter.call("citrine_hash_compute")
          emitter.move(S3, V0)

          # 1. Check if key already exists to update in-place
          emitter.lw(T0, 4, S0) # cap
          emitter.addiu(S4, T0, -1)
          emitter.and_(S5, S3, S4)
          emitter.ori(S6, ZERO, 0) # step_count
          emitter.label("hset_upd_probe")
          emitter.lw(T0, 4, S0)
          emitter.sltu(T1, S6, T0)
          emitter.beqz(T1, "hset_chk_grow")
          emitter.nop
          emitter.lw(T2, 8, S0) # entries_ptr
          emitter.sll(T3, S5, 4)
          emitter.addu(T3, T2, T3) # slot_ptr
          emitter.lw(T4, 0, T3)    # state
          emitter.beqz(T4, "hset_chk_grow")
          emitter.nop
          emitter.ori(T5, ZERO, 1)
          emitter.bne(T4, T5, "hset_upd_next")
          emitter.nop
          emitter.lw(T5, 4, T3) # slot_hash
          emitter.bne(T5, S3, "hset_upd_next")
          emitter.nop
          emitter.lw(A0, 8, T3) # slot_key
          emitter.move(A1, S1)
          emitter.call("Citrine_ValEq")
          emitter.beqz(V0, "hset_upd_next")
          emitter.nop
          # Found existing key! Update value in place
          emitter.lw(T2, 8, S0)
          emitter.sll(T3, S5, 4)
          emitter.addu(T3, T2, T3)
          emitter.sw(S2, 12, T3)
          emitter.jump("hset_done")
          emitter.nop

          emitter.label("hset_upd_next")
          emitter.addiu(S5, S5, 1)
          emitter.and_(S5, S5, S4)
          emitter.addiu(S6, S6, 1)
          emitter.jump("hset_upd_probe")
          emitter.nop

          # 2. Check load factor: (used_slots + 1) * 4 > cap * 3 -> grow 2x & rehash!
          emitter.label("hset_chk_grow")
          emitter.lw(T0, 4, S0)  # cap
          emitter.lw(T1, 12, S0) # used_slots
          emitter.addiu(T1, T1, 1)
          emitter.sll(T1, T1, 2) # (used + 1) * 4
          emitter.sll(T2, T0, 1)
          emitter.addu(T2, T2, T0) # cap * 3
          emitter.sltu(T3, T2, T1)
          emitter.beqz(T3, "hset_insert_new")
          emitter.nop

          # Rehash into 2x table (purges all tombstones!).
          # Keep 4(S0) == old_cap and 8(S0) == old_entries across Citrine_PointerMallocAtomic
          # so any auto-GC triggered during allocation never scans past old_entries!
          emitter.move(S4, T0)   # old_cap
          emitter.lw(S5, 8, S0)  # old_entries
          emitter.sll(A0, S4, 5) # new_cap * 16 = old_cap * 32 bytes
          emitter.call("Citrine_PointerMallocAtomic")
          emitter.sll(T4, S4, 1) # new_cap = old_cap * 2
          emitter.sw(T4, 4, S0)
          emitter.sw(V0, 8, S0)
          emitter.lw(T0, 0, S0)  # live size
          emitter.sw(T0, 12, S0) # used_slots = live size (0 tombstones!)

          emitter.move(S6, ZERO) # i = 0
          emitter.label("hset_rehash_loop")
          emitter.sltu(T0, S6, S4)
          emitter.beqz(T0, "hset_rehash_done")
          emitter.nop
          emitter.sll(T1, S6, 4)
          emitter.addu(T1, S5, T1) # old_slot
          emitter.lw(T2, 0, T1)    # state
          emitter.ori(T3, ZERO, 1)
          emitter.bne(T2, T3, "hset_rehash_next")
          emitter.nop
          emitter.lw(T4, 4, T1)  # hash
          emitter.lw(T5, 8, T1)  # key
          emitter.lw(T6, 12, T1) # val
          emitter.lw(T7, 4, S0)  # new_cap
          emitter.addiu(T7, T7, -1)
          emitter.and_(T8, T4, T7) # probe idx
          emitter.lw(T9, 8, S0)    # new_entries
          emitter.label("hset_rehash_probe")
          emitter.sll(T2, T8, 4)
          emitter.addu(T2, T9, T2)
          emitter.lw(T3, 0, T2)
          emitter.beqz(T3, "hset_rehash_place")
          emitter.nop
          emitter.addiu(T8, T8, 1)
          emitter.and_(T8, T8, T7)
          emitter.jump("hset_rehash_probe")
          emitter.nop
          emitter.label("hset_rehash_place")
          emitter.ori(T3, ZERO, 1)
          emitter.sw(T3, 0, T2)
          emitter.sw(T4, 4, T2)
          emitter.sw(T5, 8, T2)
          emitter.sw(T6, 12, T2)
          emitter.label("hset_rehash_next")
          emitter.addiu(S6, S6, 1)
          emitter.jump("hset_rehash_loop")
          emitter.nop

          emitter.label("hset_rehash_done")
          emitter.move(A0, S5)
          emitter.call("Citrine_PointerFree")

          # 3. Insert brand-new key into first tombstone or empty slot
          emitter.label("hset_insert_new")
          emitter.lw(T0, 4, S0)
          emitter.addiu(S4, T0, -1)
          emitter.and_(S5, S3, S4)
          emitter.lw(T2, 8, S0)
          emitter.label("hset_ins_probe")
          emitter.sll(T3, S5, 4)
          emitter.addu(T3, T2, T3)
          emitter.lw(T4, 0, T3) # state
          emitter.ori(T5, ZERO, 1)
          emitter.bne(T4, T5, "hset_ins_place")
          emitter.nop
          emitter.addiu(S5, S5, 1)
          emitter.and_(S5, S5, S4)
          emitter.jump("hset_ins_probe")
          emitter.nop

          emitter.label("hset_ins_place")
          emitter.bnez(T4, "hset_ins_tomb") # if state == 2 (tombstone), used_slots already counted it!
          emitter.nop
          emitter.lw(T6, 12, S0)
          emitter.addiu(T6, T6, 1)
          emitter.sw(T6, 12, S0)
          emitter.label("hset_ins_tomb")
          emitter.ori(T5, ZERO, 1)
          emitter.sw(T5, 0, T3)
          emitter.sw(S3, 4, T3)
          emitter.sw(S1, 8, T3)
          emitter.sw(S2, 12, T3)
          emitter.lw(T6, 0, S0)
          emitter.addiu(T6, T6, 1)
          emitter.sw(T6, 0, S0)

          emitter.label("hset_done")
          emitter.move(V0, S2)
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
        when "Citrine_HashGet", "Citrine_HashGetNil" # A0 = h, A1 = key -> V0 = val (0/nil if missing)
          label_pfx = sname == "Citrine_HashGet" ? "hget" : "hgetn"
          emitter.bnez(A0, "#{label_pfx}_ok")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("#{label_pfx}_ok")
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP) # h
          emitter.sw(S1, 36, SP) # key
          emitter.sw(S2, 32, SP) # hash
          emitter.sw(S3, 28, SP) # mask
          emitter.sw(S4, 24, SP) # idx
          emitter.sw(S5, 20, SP) # steps

          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.move(A0, S1)
          emitter.call("citrine_hash_compute")
          emitter.move(S2, V0)
          emitter.lw(T0, 4, S0)
          emitter.addiu(S3, T0, -1)
          emitter.and_(S4, S2, S3)
          emitter.move(S5, ZERO)

          emitter.label("#{label_pfx}_loop")
          emitter.lw(T0, 4, S0)
          emitter.sltu(T1, S5, T0)
          emitter.beqz(T1, "#{label_pfx}_miss")
          emitter.nop
          emitter.lw(T2, 8, S0)
          emitter.sll(T3, S4, 4)
          emitter.addu(T3, T2, T3)
          emitter.lw(T4, 0, T3)
          emitter.beqz(T4, "#{label_pfx}_miss")
          emitter.nop
          emitter.ori(T5, ZERO, 1)
          emitter.bne(T4, T5, "#{label_pfx}_next")
          emitter.nop
          emitter.lw(T5, 4, T3)
          emitter.bne(T5, S2, "#{label_pfx}_next")
          emitter.nop
          emitter.lw(A0, 8, T3)
          emitter.move(A1, S1)
          emitter.call("Citrine_ValEq")
          emitter.beqz(V0, "#{label_pfx}_next")
          emitter.nop
          emitter.lw(T2, 8, S0)
          emitter.sll(T3, S4, 4)
          emitter.addu(T3, T2, T3)
          emitter.lw(V0, 12, T3)
          emitter.jump("#{label_pfx}_ret")
          emitter.nop

          emitter.label("#{label_pfx}_next")
          emitter.addiu(S4, S4, 1)
          emitter.and_(S4, S4, S3)
          emitter.addiu(S5, S5, 1)
          emitter.jump("#{label_pfx}_loop")
          emitter.nop

          emitter.label("#{label_pfx}_miss")
          emitter.move(V0, ZERO)

          emitter.label("#{label_pfx}_ret")
          emitter.lw(S5, 20, SP)
          emitter.lw(S4, 24, SP)
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_HashHasKey" # A0 = h, A1 = key -> V0 = 1 or 0
          emitter.bnez(A0, "hhk_ok")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("hhk_ok")
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP)
          emitter.sw(S1, 36, SP)
          emitter.sw(S2, 32, SP)
          emitter.sw(S3, 28, SP)
          emitter.sw(S4, 24, SP)
          emitter.sw(S5, 20, SP)
          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.move(A0, S1)
          emitter.call("citrine_hash_compute")
          emitter.move(S2, V0)
          emitter.lw(T0, 4, S0)
          emitter.addiu(S3, T0, -1)
          emitter.and_(S4, S2, S3)
          emitter.move(S5, ZERO)
          emitter.label("hhk_loop")
          emitter.lw(T0, 4, S0)
          emitter.sltu(T1, S5, T0)
          emitter.beqz(T1, "hhk_no")
          emitter.nop
          emitter.lw(T2, 8, S0)
          emitter.sll(T3, S4, 4)
          emitter.addu(T3, T2, T3)
          emitter.lw(T4, 0, T3)
          emitter.beqz(T4, "hhk_no")
          emitter.nop
          emitter.ori(T5, ZERO, 1)
          emitter.bne(T4, T5, "hhk_next")
          emitter.nop
          emitter.lw(T5, 4, T3)
          emitter.bne(T5, S2, "hhk_next")
          emitter.nop
          emitter.lw(A0, 8, T3)
          emitter.move(A1, S1)
          emitter.call("Citrine_ValEq")
          emitter.bnez(V0, "hhk_yes")
          emitter.nop
          emitter.label("hhk_next")
          emitter.addiu(S4, S4, 1)
          emitter.and_(S4, S4, S3)
          emitter.addiu(S5, S5, 1)
          emitter.jump("hhk_loop")
          emitter.nop
          emitter.label("hhk_yes")
          emitter.ori(V0, ZERO, 1)
          emitter.jump("hhk_ret")
          emitter.nop
          emitter.label("hhk_no")
          emitter.move(V0, ZERO)
          emitter.label("hhk_ret")
          emitter.lw(S5, 20, SP)
          emitter.lw(S4, 24, SP)
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_HashDelete" # A0 = h, A1 = key -> V0 = deleted_val (0/nil if missing)
          emitter.bnez(A0, "hdel_ok")
          emitter.nop
          emitter.move(V0, ZERO)
          emitter.jr(RA)
          emitter.nop
          emitter.label("hdel_ok")
          emitter.addiu(SP, SP, -48)
          emitter.sw(RA, 44, SP)
          emitter.sw(S0, 40, SP)
          emitter.sw(S1, 36, SP)
          emitter.sw(S2, 32, SP)
          emitter.sw(S3, 28, SP)
          emitter.sw(S4, 24, SP)
          emitter.sw(S5, 20, SP)
          emitter.move(S0, A0)
          emitter.move(S1, A1)
          emitter.move(A0, S1)
          emitter.call("citrine_hash_compute")
          emitter.move(S2, V0)
          emitter.lw(T0, 4, S0)
          emitter.addiu(S3, T0, -1)
          emitter.and_(S4, S2, S3)
          emitter.move(S5, ZERO)
          emitter.label("hdel_loop")
          emitter.lw(T0, 4, S0)
          emitter.sltu(T1, S5, T0)
          emitter.beqz(T1, "hdel_miss")
          emitter.nop
          emitter.lw(T2, 8, S0)
          emitter.sll(T3, S4, 4)
          emitter.addu(T3, T2, T3)
          emitter.lw(T4, 0, T3)
          emitter.beqz(T4, "hdel_miss")
          emitter.nop
          emitter.ori(T5, ZERO, 1)
          emitter.bne(T4, T5, "hdel_next")
          emitter.nop
          emitter.lw(T5, 4, T3)
          emitter.bne(T5, S2, "hdel_next")
          emitter.nop
          emitter.lw(A0, 8, T3)
          emitter.move(A1, S1)
          emitter.call("Citrine_ValEq")
          emitter.beqz(V0, "hdel_next")
          emitter.nop
          # Mark tombstone (state = 2), clear key & val, decrement size
          emitter.lw(T2, 8, S0)
          emitter.sll(T3, S4, 4)
          emitter.addu(T3, T2, T3)
          emitter.lw(V0, 12, T3)
          emitter.ori(T5, ZERO, 2)
          emitter.sw(T5, 0, T3)
          emitter.sw(ZERO, 8, T3)
          emitter.sw(ZERO, 12, T3)
          emitter.lw(T6, 0, S0)
          emitter.addiu(T6, T6, -1)
          emitter.sw(T6, 0, S0)
          emitter.jump("hdel_ret")
          emitter.nop
          emitter.label("hdel_next")
          emitter.addiu(S4, S4, 1)
          emitter.and_(S4, S4, S3)
          emitter.addiu(S5, S5, 1)
          emitter.jump("hdel_loop")
          emitter.nop
          emitter.label("hdel_miss")
          emitter.move(V0, ZERO)
          emitter.label("hdel_ret")
          emitter.lw(S5, 20, SP)
          emitter.lw(S4, 24, SP)
          emitter.lw(S3, 28, SP)
          emitter.lw(S2, 32, SP)
          emitter.lw(S1, 36, SP)
          emitter.lw(S0, 40, SP)
          emitter.lw(RA, 44, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 48)
        when "Citrine_HashKeys", "Citrine_HashValues" # A0 = h -> V0 = Array
          is_keys = (sname == "Citrine_HashKeys")
          pfx = is_keys ? "hkeys" : "hvals"
          field_off = is_keys ? 8 : 12
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.sw(S0, 24, SP) # h
          emitter.sw(S1, 20, SP) # out_arr
          emitter.sw(S2, 16, SP) # i
          emitter.move(S0, A0)
          emitter.beqz(S0, "#{pfx}_empty")
          emitter.nop
          emitter.lw(A0, 0, S0) # size
          emitter.call("Citrine_ArrayNew")
          emitter.move(S1, V0)
          emitter.move(S2, ZERO)
          emitter.label("#{pfx}_loop")
          emitter.lw(T0, 4, S0) # cap
          emitter.sltu(T1, S2, T0)
          emitter.beqz(T1, "#{pfx}_done")
          emitter.nop
          emitter.lw(T2, 8, S0)
          emitter.sll(T3, S2, 4)
          emitter.addu(T3, T2, T3)
          emitter.lw(T4, 0, T3)
          emitter.ori(T5, ZERO, 1)
          emitter.bne(T4, T5, "#{pfx}_next")
          emitter.nop
          emitter.move(A0, S1)
          emitter.lw(A1, field_off, T3)
          emitter.call("Citrine_ArrayPush")
          emitter.label("#{pfx}_next")
          emitter.addiu(S2, S2, 1)
          emitter.jump("#{pfx}_loop")
          emitter.nop
          emitter.label("#{pfx}_empty")
          emitter.ori(A0, ZERO, 4)
          emitter.call("Citrine_ArrayNew")
          emitter.move(S1, V0)
          emitter.label("#{pfx}_done")
          emitter.move(V0, S1)
          emitter.lw(S2, 16, SP)
          emitter.lw(S1, 20, SP)
          emitter.lw(S0, 24, SP)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        when "Citrine_HashSize" # A0 = h -> V0 = size
          emitter.beqz(A0, "hsz_z")
          emitter.nop
          emitter.lw(V0, 0, A0)
          emitter.jr(RA)
          emitter.nop
          emitter.label("hsz_z")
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
