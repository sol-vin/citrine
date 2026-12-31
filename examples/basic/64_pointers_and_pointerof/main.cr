# ==============================================================================
# Basic 64 — Pointers and `pointerof`
# Crystal 1.22 Book: Syntax and Semantics -> Low-level primitives -> pointerof
# ==============================================================================
# `pointerof(var)` obtains a typed `Pointer(T)` to a variable's memory slot,
# allowing direct low-level `.value` dereferencing and indexed pointer access.

INITIAL_REGISTER_WORD = 0x1200
UPDATED_REGISTER_WORD = 0x3400

# === FEATURE: `pointerof(var)` & Typed `Pointer(T)#value` Dereferencing ===
register_shadow : Int32 = INITIAL_REGISTER_WORD
ptr : Pointer(Int32) = pointerof(register_shadow)

before_write = ptr.value
ptr.value = UPDATED_REGISTER_WORD

puts "[64_pointers_and_pointerof] Before pointer write: #{before_write}"
puts "[64_pointers_and_pointerof] Variable after ptr.value=: #{register_shadow}"
