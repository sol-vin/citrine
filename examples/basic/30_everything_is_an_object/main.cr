# ==============================================================================
# Basic 30 — Everything is an Object
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Everything is an Object
# ==============================================================================
# Crystal has no split between "primitive" values and objects: integers, floats,
# booleans, characters, and strings all respond directly to method calls.

NEGATIVE_OFFSET = -128
CLAMP_MIN_BOUND =    0
CLAMP_MAX_BOUND =  255
SAMPLE_VALUE    =  300

# === FEATURE: Method Calls Directly on Value Primitives ===
abs_offset = NEGATIVE_OFFSET.abs
clamped_byte = SAMPLE_VALUE.clamp(CLAMP_MIN_BOUND, CLAMP_MAX_BOUND)
bool_string = true.to_s

puts "[30_everything_is_an_object] (-128).abs => #{abs_offset}"
puts "[30_everything_is_an_object] 300.clamp(0, 255) => #{clamped_byte}"
puts "[30_everything_is_an_object] true.to_s => #{bool_string}"
