# ==============================================================================
# Basic 46 — Constants
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Constants
# ==============================================================================
# Constants begin with a capital letter (conventionally `SCREAMING_SNAKE_CASE`)
# and can be declared at top level or scoped cleanly inside modules with `::`.

TOP_LEVEL_MAGIC_TAG = "CITRINE_PS2"

# === FEATURE: Top-Level & Module-Scoped `::` Constants ===
module GsHardwareLimits
  MAX_VRAM_BYTES   = 4_194_304
  PAGE_SIZE_BYTES  =     8_192
  TOTAL_VRAM_PAGES = MAX_VRAM_BYTES // PAGE_SIZE_BYTES
end

puts "[46_constants] TOP_LEVEL_MAGIC_TAG: #{TOP_LEVEL_MAGIC_TAG}"
puts "[46_constants] GsHardwareLimits::MAX_VRAM_BYTES: #{GsHardwareLimits::MAX_VRAM_BYTES}"
puts "[46_constants] GsHardwareLimits::TOTAL_VRAM_PAGES: #{GsHardwareLimits::TOTAL_VRAM_PAGES}"
