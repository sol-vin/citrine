# ==============================================================================
# Basic 54 — Macro Hooks (`inherited`) and Fresh Variables (`%var`)
# Crystal 1.22 Book: Syntax and Semantics -> Macros -> Hooks & Fresh Variables
# ==============================================================================
# - `macro inherited` runs automatically whenever a subclass inherits a base type.
# - `%temp` declares a hygienic fresh variable inside a macro that never collides
#   with caller variables of the same name.

OUTER_CALLER_TEMP = 999
INPUT_VALUE_A     =  12
INPUT_VALUE_B     =  20

# === FEATURE: `macro inherited` Hook & Hygienic `%temp` Macro Variables ===
class PacketBase
  macro inherited
    def packet_type_name : String
      "{{@type.name}}"
    end
  end
end

class Vu1KickPacket < PacketBase
end

macro hygienic_double_sum(lhs, rhs)
  %temp = ({{lhs}}) + ({{rhs}})
  %temp + %temp
end

temp = OUTER_CALLER_TEMP
doubled = hygienic_double_sum(INPUT_VALUE_A, INPUT_VALUE_B)

pkt = Vu1KickPacket.new
puts "[54_macro_hooks_and_hygiene] Hook packet_type_name: #{pkt.packet_type_name}"
puts "[54_macro_hooks_and_hygiene] Hygienic macro result: #{doubled} (caller temp preserved=#{temp})"
