# ==============================================================================
# Basic 18 — Local Variables
# Crystal 1.22 Book: Syntax and Semantics -> Local Variables
# ==============================================================================
# Local variables start with a lowercase letter or `_` and require no keyword to
# declare—their type is inferred automatically from each assigned expression,
# and reassigning a value of a new type re-binds the variable's current type.

NUMERIC_READING_MV = 3_300
CALIBRATED_STATUS  = "NOMINAL_3V3"

# === FEATURE: Implicit Declaration & Reassignment Type Re-Binding ===
sensor_value = NUMERIC_READING_MV
puts "[18_local_variables] Initial Int32 binding: #{sensor_value}"

sensor_value = CALIBRATED_STATUS
puts "[18_local_variables] Re-bound String value: #{sensor_value}"
