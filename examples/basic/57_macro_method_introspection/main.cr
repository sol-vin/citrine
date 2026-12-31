# ==============================================================================
# Basic 57 — Macro Method Introspection (`@type.methods`)
# Crystal 1.22 Book: Syntax and Semantics -> Macros -> Method Reflection
# ==============================================================================
# `@type.methods` lets compile-time macros inspect every method defined on a
# type, including its `name`, typed `args`, `return_type`, and `visibility`.

SAMPLE_BASE_GAIN = 12
SAMPLE_BOOST     =  4

# === FEATURE: Walking `@type.methods` (`args`, `return_type`, `visibility`) ===
class AudioMixerUnit
  def master_gain(base : Int32, boost : Int32) : Int32
    clamp_internal(base + boost)
  end

  def mute_all : Bool
    true
  end

  private def clamp_internal(raw : Int32) : Int32
    raw
  end

  macro build_public_catalog!
    def public_signatures : String
      {% sigs = [] of String %}
      {% for m in @type.methods %}
        {% if m.visibility == :public && m.name != "initialize" %}
          {% arg_list = m.args.map { |a| "#{a.name}:#{a.restriction}" }.join(",") %}
          {% sigs << "#{m.name}(#{arg_list})->#{m.return_type}" %}
        {% end %}
      {% end %}
      {{ sigs.join(" | ") }}
    end
  end

  build_public_catalog!
end

mixer = AudioMixerUnit.new
puts "[57_macro_method_introspection] Public API: #{mixer.public_signatures}"
puts "[57_macro_method_introspection] master_gain=#{mixer.master_gain(SAMPLE_BASE_GAIN, SAMPLE_BOOST)}"
