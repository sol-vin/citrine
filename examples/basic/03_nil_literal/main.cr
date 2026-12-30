# ==============================================================================
# Basic 03 — Nil Literal
# Crystal 1.22 Book: Syntax and Semantics -> Literals -> Nil
# ==============================================================================
# The `Nil` type has exactly one value, written `nil`, representing the explicit
# absence of a value without unsafe raw null pointers.

# === FEATURE: `nil` Literal & `.nil?` Identity Check ===
empty_save_slot = nil

puts "[03_nil_literal] Value inspect: #{empty_save_slot.inspect}"
puts "[03_nil_literal] Is value nil?: #{empty_save_slot.nil?}"
