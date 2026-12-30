# ==============================================================================
# Basic 33 — Method Overloading
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Overloading
# ==============================================================================
# Multiple methods can share the same name when they differ in argument count
# (arity) or parameter type restrictions; Crystal resolves the exact match at
# compile time.

SINGLE_SECTOR_LBA =  32
RANGE_START_LBA   = 100
RANGE_END_LBA     = 115

# === FEATURE: Compile-Time Method Overloading by Type & Arity ===
def describe_target(lba : Int32) : String
  "sector_lba=#{lba}"
end

def describe_target(path : String) : String
  "vfs_path=#{path}"
end

def describe_target(start_lba : Int32, end_lba : Int32) : String
  "extent=#{start_lba}..#{end_lba}"
end

puts "[33_method_overloading] Int32 overload: #{describe_target(SINGLE_SECTOR_LBA)}"
puts "[33_method_overloading] String overload: #{describe_target("BGM/TRACK01.CAS")}"
puts "[33_method_overloading] 2-arg overload: #{describe_target(RANGE_START_LBA, RANGE_END_LBA)}"
