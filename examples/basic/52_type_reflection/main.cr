# ==============================================================================
# Basic 52 — Type Reflection (`is_a?`, `nil?`, `responds_to?`, `as`, `as?`, `typeof`)
# Crystal 1.22 Book: Syntax and Semantics -> Type Reflection
# ==============================================================================
# Crystal provides zero-overhead compile-time and tagged-union type reflection:
# - `is_a?(T)` / `nil?` / `responds_to?(:method)` inspect runtime/static capabilities.
# - `as(T)` performs a checked cast; `as?(T)` returns `nil` instead of raising.
# - `typeof(expr)` queries an expression's compile-time type.

SAMPLE_TEXT_PAYLOAD = "CBF2_FONT"
SAMPLE_INT_PAYLOAD  = 48_000

# === FEATURE: `is_a?`, `nil?`, `responds_to?`, `as`, `as?`, and `typeof` ===
payload : Int32 | String = SAMPLE_TEXT_PAYLOAD

is_str = payload.is_a?(String)
is_empty_nil = payload.nil?
can_upcase = payload.responds_to?(:upcase)
strict_str = payload.as(String)
soft_int = payload.as?(Int32)
compile_type_id = typeof(SAMPLE_INT_PAYLOAD)

puts "[52_type_reflection] is_a?(String): #{is_str}, nil?: #{is_empty_nil}"
puts "[52_type_reflection] responds_to?(:upcase): #{can_upcase}"
puts "[52_type_reflection] as(String): #{strict_str}, as?(Int32): #{soft_int.inspect}"
puts "[52_type_reflection] typeof(SAMPLE_INT_PAYLOAD): #{compile_type_id}"
