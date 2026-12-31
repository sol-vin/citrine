# ==============================================================================
# Basic 56 — Macro Instance Variable Introspection (`@type.instance_vars`)
# Crystal 1.22 Book: Syntax and Semantics -> Macros -> Type & Ivar Reflection
# ==============================================================================
# Inside a class or struct macro, `@type.instance_vars` exposes every declared
# instance variable's `name`, static `type`, and `default_value` at compile time.

DEFAULT_SHIELD_ENERGY = 100
DEFAULT_HEAT_LEVEL    =   0
DAMAGED_SHIELD_ENERGY =  42
ELEVATED_HEAT_LEVEL   =  85

# === FEATURE: Iterating `@type.instance_vars` for Names, Types & Defaults ===
class ShipTelemetry
  property callsign : String = "VANGUARD"
  property shield : Int32 = DEFAULT_SHIELD_ENERGY
  property heat : Int32 = DEFAULT_HEAT_LEVEL

  macro derive_field_tools!
    def field_manifest : String
      {% parts = [] of String %}
      {% for ivar in @type.instance_vars %}
        {% parts << "#{ivar.name}:#{ivar.type}" %}
      {% end %}
      {{ parts.join(", ") }}
    end

    def reset_defaults! : Nil
      {% for ivar in @type.instance_vars %}
        {% if ivar.has_default_value? %}
          @{{ ivar.name.id }} = {{ ivar.default_value }}
        {% end %}
      {% end %}
      nil
    end
  end

  derive_field_tools!
end

ship = ShipTelemetry.new
ship.shield = DAMAGED_SHIELD_ENERGY
ship.heat = ELEVATED_HEAT_LEVEL
ship.reset_defaults!

puts "[56_macro_ivar_introspection] Fields: #{ship.field_manifest}"
puts "[56_macro_ivar_introspection] After reset_defaults!: shield=#{ship.shield}, heat=#{ship.heat}"
