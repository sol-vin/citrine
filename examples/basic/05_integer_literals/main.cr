# ==============================================================================
# Basic 05 — Integer Literals
# Crystal 1.22 Book: Syntax and Semantics -> Literals -> Integers
# ==============================================================================
# Integer literals support underscores `_` for visual grouping, multiple radices
# (`0x` hexadecimal, `0b` binary, `0o` octal), and explicit bit-width suffixes
# (`_i32`, `_u8`, `_u16`, `_u32`).

# === FEATURE: Decimal Separators, Radix Prefixes & Width Suffixes ===
EE_MAIN_RAM_BYTES  =  33_554_432_i32 # Decimal with `_` thousands grouping
SPRAM_BASE_HEX     = 0x7000_0000_u32 # Hexadecimal (`0x`) unsigned 32-bit
PAD_DPAD_MASK_BIN  =  0b1111_0000_u8 # Binary (`0b`) unsigned 8-bit
UNIX_READ_PERM_OCT =       0o644_i32 # Octal (`0o`) signed 32-bit
FULL_ALPHA_CHANNEL =          255_u8 # Explicit UInt8 suffix

puts "[05_integer_literals] EE_MAIN_RAM_BYTES (decimal): #{EE_MAIN_RAM_BYTES}"
puts "[05_integer_literals] SPRAM_BASE_HEX (0x7000_0000): #{SPRAM_BASE_HEX}"
puts "[05_integer_literals] PAD_DPAD_MASK_BIN (0b1111_0000): #{PAD_DPAD_MASK_BIN}"
puts "[05_integer_literals] UNIX_READ_PERM_OCT (0o644): #{UNIX_READ_PERM_OCT}"
puts "[05_integer_literals] FULL_ALPHA_CHANNEL (255_u8): #{FULL_ALPHA_CHANNEL}"
