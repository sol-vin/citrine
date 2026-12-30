# ==============================================================================
# Basic 16 — Proc Literal
# Crystal 1.22 Book: Syntax and Semantics -> Literals -> Proc
# ==============================================================================
# A `Proc` literal `->(param : Type) { body }` creates a first-class function
# value that can be stored in a variable and invoked via `.call(...)`.

DVD_SECTOR_BYTES  = 2_048
TEST_SECTOR_COUNT =    16

# === FEATURE: `->(...) { ... }` Proc Literal & `.call` Invocation ===
sectors_to_bytes = ->(sectors : Int32) { sectors * DVD_SECTOR_BYTES }

byte_total = sectors_to_bytes.call(TEST_SECTOR_COUNT)

puts "[16_proc_literal] Sectors input: #{TEST_SECTOR_COUNT}"
puts "[16_proc_literal] sectors_to_bytes.call(#{TEST_SECTOR_COUNT}) => #{byte_total} bytes"
