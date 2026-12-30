# ==============================================================================
# Basic 31 — Classes, `initialize`, and Instance Variables
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Classes and Methods
# ==============================================================================
# Classes allocate reference objects via `.new`, which delegates to `initialize`.
# Prefixing parameters with `@` assigns `@instance_variables` directly, and
# `getter` / `property` generate clean accessor methods.

INITIAL_SHIELD_ENERGY = 100
DAMAGE_AMOUNT         =  35

# === FEATURE: `class`, `initialize(@ivar)`, `getter`, and `property` ===
class ShieldEmitter
  getter label : String
  property energy : Int32

  def initialize(@label : String, @energy : Int32)
  end

  def absorb(hit_points : Int32)
    @energy -= hit_points
  end
end

shield = ShieldEmitter.new("Aegis-MK2", INITIAL_SHIELD_ENERGY)
shield.absorb(DAMAGE_AMOUNT)

puts "[31_classes_and_ivar] Shield label: #{shield.label}"
puts "[31_classes_and_ivar] Remaining energy: #{shield.energy}"
