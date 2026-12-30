# ==============================================================================
# Basic 11 — Hash Literal
# Crystal 1.22 Book: Syntax and Semantics -> Literals -> Hash
# ==============================================================================
# `Hash` literals map keys to values using `=>` rocket syntax (`{k => v}`).
# Empty hashes declare explicit key and value types via `{} of K => V`.

EE_RAM_KB   = 32_768
GS_VRAM_KB  =  4_096
SPU2_RAM_KB =  2_048
SCRATCH_KB  =     16

# === FEATURE: `{key => value}` Hash Literal & Typed Empty `{} of K => V` ===
memory_banks_kb = {
  "EE_RDRAM" => EE_RAM_KB,
  "GS_VRAM"  => GS_VRAM_KB,
  "SPU2_RAM" => SPU2_RAM_KB,
}

cache_sizes_kb = {} of String => Int32
cache_sizes_kb["SPRAM"] = SCRATCH_KB

puts "[11_hash_literal] Banks count: #{memory_banks_kb.size}"
puts "[11_hash_literal] EE_RDRAM => #{memory_banks_kb["EE_RDRAM"]} KB, GS_VRAM => #{memory_banks_kb["GS_VRAM"]} KB"
puts "[11_hash_literal] SPRAM => #{cache_sizes_kb["SPRAM"]} KB"
