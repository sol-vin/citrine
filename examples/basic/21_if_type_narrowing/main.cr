# ==============================================================================
# Basic 21 — `if` Type Narrowing
# Crystal 1.22 Book: Syntax and Semantics -> Control Expressions -> if (Type Narrowing)
# ==============================================================================
# When an `if` condition checks `if var` or `if var.is_a?(Type)`, Crystal
# automatically narrows `var`'s type inside that branch so type-specific methods
# can be called safely with zero explicit casts.

HEADER_PREFIX = "slus_20900"
USE_TEXT_TAG  = true
FALLBACK_CODE = 20900

# === FEATURE: Flow-Sensitive `if var` and `if var.is_a?(Type)` Narrowing ===
optional_title : String? = HEADER_PREFIX
if optional_title
  # Inside this branch, `optional_title` is guaranteed non-nil (`String`).
  puts "[21_if_type_narrowing] Non-nil upcase: #{optional_title.upcase}"
end

packet_tag : Int32 | String = USE_TEXT_TAG ? HEADER_PREFIX : FALLBACK_CODE
if packet_tag.is_a?(String)
  # Narrowed from `Int32 | String` to `String`.
  puts "[21_if_type_narrowing] String bytesize: #{packet_tag.bytesize}"
else
  # Narrowed to `Int32` in the `else` branch.
  puts "[21_if_type_narrowing] Numeric code: #{packet_tag}"
end
