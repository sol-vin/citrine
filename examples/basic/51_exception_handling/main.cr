# ==============================================================================
# Basic 51 — Exception Handling (`raise`, `rescue`, `else`, `ensure`)
# Crystal 1.22 Book: Syntax and Semantics -> Exception Handling
# ==============================================================================
# Crystal handles recoverable errors using `raise` and structured
# `begin` / `rescue` / `else` / `ensure` blocks, including typed rescue clauses
# for custom `Exception` subclasses.

MAX_ALLOWED_SECTORS = 256
INVALID_REQUEST     = 512
VALID_REQUEST       =  64

# === FEATURE: Custom `Exception`, `raise`, Typed `rescue`, `else`, & `ensure` ===
class SectorBoundsError < Exception
end

def read_extent_checked(sector_count : Int32) : String
  cleanup_ran = false
  outcome = begin
    if sector_count > MAX_ALLOWED_SECTORS
      raise SectorBoundsError.new("Requested #{sector_count} > max #{MAX_ALLOWED_SECTORS}")
    end
    "READ_OK(#{sector_count})"
  rescue ex : SectorBoundsError
    "RESCUED(#{ex.message})"
  ensure
    # `ensure` ALWAYS executes whether an exception was raised or not!
    cleanup_ran = true
  end
  "#{outcome} [ensure=#{cleanup_ran}]"
end

puts "[51_exception_handling] Valid call: #{read_extent_checked(VALID_REQUEST)}"
puts "[51_exception_handling] Faulting call: #{read_extent_checked(INVALID_REQUEST)}"
