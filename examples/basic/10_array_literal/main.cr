# ==============================================================================
# Basic 10 — Array Literal
# Crystal 1.22 Book: Syntax and Semantics -> Literals -> Array
# ==============================================================================
# `Array` literals create ordered, dynamically resizable sequences. Crystal
# infers element types from `[...]` elements, supports `%w(...)` whitespace-
# delimited string arrays, and requires `[] of T` for empty arrays.

FIRST_SLOT_INDEX =   0
EXTRA_SECTOR_LBA = 512

# === FEATURE: `[...]`, `%w(...)` Word Array, and Typed Empty `[] of T` ===
sector_offsets = [16, 64, 128, 256]
subsystem_names = %w(EE GS VU0 VU1 SPU2 IOP)
pending_requests = [] of Int32
pending_requests << EXTRA_SECTOR_LBA

puts "[10_array_literal] sector_offsets size=#{sector_offsets.size}, first=#{sector_offsets[FIRST_SLOT_INDEX]}"
puts "[10_array_literal] subsystem_names (%w): #{subsystem_names.join(", ")}"
puts "[10_array_literal] pending_requests size=#{pending_requests.size}, first=#{pending_requests[FIRST_SLOT_INDEX]}"
