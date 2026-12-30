# ==============================================================================
# Basic 43 — Modules (`include` and `extend`)
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Modules
# ==============================================================================
# A `module` groups reusable methods without standalone instantiation:
# - `include ModuleName` mixes methods into instances of a type.
# - `extend ModuleName` attaches methods directly to the type itself.

DEFAULT_SECTOR_ALIGN = 2_048

# === FEATURE: Mixing Modules via `include` (Instance) and `extend` (Type) ===
module IdentifiableMixin
  def tag_line : String
    "asset:#{label}"
  end
end

module AlignmentRules
  def sector_alignment_bytes : Int32
    DEFAULT_SECTOR_ALIGN
  end
end

class PakEntry
  include IdentifiableMixin
  extend AlignmentRules

  getter label : String

  def initialize(@label : String)
  end
end

entry = PakEntry.new("STAGE01.CBM")
puts "[43_modules_include_extend] Instance mixin (`include`): #{entry.tag_line}"
puts "[43_modules_include_extend] Type mixin (`extend`): #{PakEntry.sector_alignment_bytes} bytes"
