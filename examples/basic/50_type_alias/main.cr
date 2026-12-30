# ==============================================================================
# Basic 50 — Type `alias`
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Alias
# ==============================================================================
# `alias` introduces a descriptive compile-time name for an existing or composite
# type without runtime wrapper overhead.

SAMPLE_LBA_OFFSET = 1_024
SAMPLE_BYTE_SIZE  = 8_192

# === FEATURE: `alias` Naming Composite Tuple & Union Signatures ===
alias SectorExtent = Tuple(Int32, Int32)
alias HeaderValue = Int32 | String

def format_extent(ext : SectorExtent) : String
  "lba=#{ext[0]}, bytes=#{ext[1]}"
end

boot_extent : SectorExtent = {SAMPLE_LBA_OFFSET, SAMPLE_BYTE_SIZE}
header_attr : HeaderValue = "ISO9660_UDF"

puts "[50_type_alias] SectorExtent: #{format_extent(boot_extent)}"
puts "[50_type_alias] HeaderValue: #{header_attr}"
