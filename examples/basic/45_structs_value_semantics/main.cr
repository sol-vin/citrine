# ==============================================================================
# Basic 45 — Structs and Value Semantics
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Structs
# ==============================================================================
# Unlike `class` (which passes heap references), a `struct` is a value type:
# assigning a struct copies its fields by value so mutating the copy leaves the
# original untouched.

INITIAL_HP = 100
MUTATED_HP =  40

# === FEATURE: Value-Copied `struct` vs. Reference-Shared `class` ===
struct ValueStats
  property hp : Int32

  def initialize(@hp : Int32)
  end
end

class ReferenceStats
  property hp : Int32

  def initialize(@hp : Int32)
  end
end

orig_struct = ValueStats.new(INITIAL_HP)
copy_struct = orig_struct
copy_struct.hp = MUTATED_HP # Mutates ONLY the independent copy

orig_class = ReferenceStats.new(INITIAL_HP)
alias_class = orig_class
alias_class.hp = MUTATED_HP # Mutates the shared reference object

puts "[45_structs_value_semantics] Struct original=#{orig_struct.hp}, copy=#{copy_struct.hp}"
puts "[45_structs_value_semantics] Class original=#{orig_class.hp}, alias=#{alias_class.hp}"
