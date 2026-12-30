# ==============================================================================
# Basic 34 — Default Values and Named Arguments
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Default & Named Arguments
# ==============================================================================
# Method parameters may specify `= default_value` fallbacks, and callers can
# pass arguments by parameter name in any self-documenting order.

DEFAULT_WIDTH_PX   = 640
DEFAULT_HEIGHT_PX  = 448
DEFAULT_VSYNC_FLAG = true
CUSTOM_HEIGHT_PX   = 512

# === FEATURE: Default Parameter Values & Named-Argument Call Sites ===
def format_display_config(
  width : Int32 = DEFAULT_WIDTH_PX,
  height : Int32 = DEFAULT_HEIGHT_PX,
  vsync : Bool = DEFAULT_VSYNC_FLAG,
) : String
  "#{width}x#{height} (vsync=#{vsync})"
end

puts "[34_default_and_named_args] All defaults: #{format_display_config}"
puts "[34_default_and_named_args] Named override: #{format_display_config(vsync: false, height: CUSTOM_HEIGHT_PX)}"
