# ==============================================================================
# Basic 44 — Generics
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Generics
# ==============================================================================
# Generic types parameterize a class or struct over one or more type variables
# `T`, generating specialized type-safe code for each concrete type at compile time.

SAMPLE_LBA_SECTOR = 4_096
SAMPLE_TRACK_NAME = "Moonrise_01"

# === FEATURE: Parametric Generic Type `class TelemetryCell(T)` ===
class TelemetryCell(T)
  property value : T

  def initialize(@value : T)
  end

  def replace(next_value : T) : T
    previous = @value
    @value = next_value
    previous
  end
end

int_cell = TelemetryCell(Int32).new(SAMPLE_LBA_SECTOR)
str_cell = TelemetryCell(String).new(SAMPLE_TRACK_NAME)

puts "[44_generics] TelemetryCell(Int32): #{int_cell.value}"
puts "[44_generics] TelemetryCell(String): #{str_cell.value}"
