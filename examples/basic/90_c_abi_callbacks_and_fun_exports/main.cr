# ==============================================================================
# Basic 90 — Bidirectional C-ABI Callbacks (`Proc#pointer`) & Exported `fun`
# Section 13: Embedded C-ABI, C/C++ Interop & Systems Primitives
# ==============================================================================
# Demonstrates two-way C <-> Crystal function interoperability on PS2 R5900:
#   1. Exporting a top-level Crystal `fun` callable directly from C
#   2. Passing a Crystal `Proc` comparator to C's `qsort`
#   3. Storing a capturing Crystal closure inside a 4-byte C `struct` function
#      pointer field AND invoking a C function pointer directly from Crystal!

@[Link(sources: ["c_src/event_bus.c"], cflags: "-O2 -I c_src")]
lib LibEventBus
  struct EventBus
    channel_id : Int32
    on_event : (Int32, Int32) -> Int32
    c_transform : (Int32) -> Int32
  end

  fun init = bus_init(bus : EventBus*, channel_id : Int32) : Void
  fun dispatch = bus_dispatch(bus : EventBus*, code : Int32, value : Int32) : Int32
  fun call_crystal_export = bus_call_crystal_export(base_score : Int32, combo_mult : Int32) : Int32
  fun sort_ints = bus_sort_ints(values : Int32*, count : UInt32, cmp_fn : (Void*, Void*) -> Int32) : Void
end

# 1. Exported top-level Crystal `fun` invoked by C's `bus_call_crystal_export`
fun crystal_scale_bonus = crystal_scale_bonus(base_score : Int32, combo_mult : Int32) : Int32
  base_score * combo_mult
end

exported_res = LibEventBus.call_crystal_export(15, 4) # (15 * 4) + 5 = 65

# 2. Crystal `Proc` comparator passed to C's `qsort`
scores = Pointer(Int32).malloc(5)
scores[0] = 42
scores[1] = 7
scores[2] = 99
scores[3] = 13
scores[4] = 25

asc_cmp = ->(pa : Void*, pb : Void*) : Int32 {
  a = pa.as(Int32*).value
  b = pb.as(Int32*).value
  a - b
}
LibEventBus.sort_ints(scores, 5_u32, asc_cmp)
sorted_csv = "#{scores[0]},#{scores[1]},#{scores[2]},#{scores[3]},#{scores[4]}"
GC.free(scores.as(Void*))

# 3. C `struct` holding 4-byte function pointers (Crystal closure + C callback)
bus = LibEventBus::EventBus.new
LibEventBus.init(pointerof(bus), 2)

bias = 100
bus.on_event = ->(code : Int32, val : Int32) : Int32 {
  bias + (code * 10) + val
}
cb_res = LibEventBus.dispatch(pointerof(bus), 3, 7) # 100 + ((3 + 2) * 10) + 7 = 157
c_fn_res = bus.c_transform.call(12)                 # (12 * 3) + 1 = 37

puts "[90_c_abi_callbacks_and_fun_exports] exported=#{exported_res} sorted=#{sorted_csv}"
puts "[90_c_abi_callbacks_and_fun_exports] struct_sz=#{sizeof(LibEventBus::EventBus)} closure_cb=#{cb_res} c_fn_ptr=#{c_fn_res}"
