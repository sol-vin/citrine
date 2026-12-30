# ==============================================================================
# Basic 04 — Bool Literal
# Crystal 1.22 Book: Syntax and Semantics -> Literals -> Bool
# ==============================================================================
# The `Bool` type has exactly two literal values: `true` and `false`.
# The prefix `!` operator negates a boolean value.

# === FEATURE: `true` and `false` Boolean Literals ===
vsync_locked = true
progressive_scan_disabled = false
progressive_scan_enabled = !progressive_scan_disabled

puts "[04_bool_literal] vsync_locked: #{vsync_locked}"
puts "[04_bool_literal] progressive_scan_disabled: #{progressive_scan_disabled}"
puts "[04_bool_literal] !progressive_scan_disabled: #{progressive_scan_enabled}"
