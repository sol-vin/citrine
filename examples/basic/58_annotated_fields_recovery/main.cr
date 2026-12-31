# ==============================================================================
# Basic 58 — Tagging Variables with Annotations & Recovering via Macros
# Crystal 1.22 Book: Syntax and Semantics -> Annotations -> Reading Annotations
# ==============================================================================
# Instance variables can be tagged with custom `@[...]` annotations and queried
# at compile time via `ivar.annotation(Tag)` to drive zero-overhead codecs.

INITIAL_POS_X       =   15
INITIAL_POS_Y       =  -20
DEFAULT_WIRE_SCALE  =    1
FIXED_POINT_SCALE   =   10
LOCAL_DEBUG_COUNTER = 9999

annotation WireField
end

# === FEATURE: Recovering `@[WireField(...)]` Metadata on `@type.instance_vars` ===
class NetTransformFrame
  @[WireField(slot: 0, scale: FIXED_POINT_SCALE)]
  property x : Int32 = INITIAL_POS_X

  @[WireField(slot: 1)]
  property y : Int32 = INITIAL_POS_Y

  # Unannotated local scratch variable — automatically skipped by the wire macro
  property debug_ticks : Int32 = LOCAL_DEBUG_COUNTER

  macro synthesize_wire_codec!
    def wire_summary : String
      segments = [] of String
      {% for ivar in @type.instance_vars %}
        {% if ann = ivar.annotation(WireField) %}
          {% slot_idx = ann[:slot] %}
          {% scale_val = ann[:scale] || DEFAULT_WIRE_SCALE %}
          segments << "slot{{ slot_idx }}=#{@{{ ivar.name.id }} * ({{ scale_val }})}"
        {% end %}
      {% end %}
      segments.join(", ")
    end
  end

  synthesize_wire_codec!
end

frame = NetTransformFrame.new
puts "[58_annotated_fields_recovery] Encoded wire fields: #{frame.wire_summary}"
