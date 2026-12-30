# ==============================================================================
# Basic 53 — Macros (`macro`, `{{ ... }}`, `{% for %}`, `{% if %}`)
# Crystal 1.22 Book: Syntax and Semantics -> Macros
# ==============================================================================
# Macros execute at compile time over AST nodes to synthesize zero-overhead
# Crystal source code before type-checking and MIPS R5900 code generation.

REGISTER_VIF0_OFFSET = 0x3800
REGISTER_GIF_OFFSET  = 0x3000

# === FEATURE: Compile-Time `macro` Interpolation (`{{ }}`) & `{% for %}` ===
macro define_register_reader(name, hex_offset)
  def read_{{name.id}}_offset : Int32
    {{hex_offset}}
  end
end

define_register_reader(:vif0, REGISTER_VIF0_OFFSET)
define_register_reader(:gif, REGISTER_GIF_OFFSET)

CHANNEL_IDS = [1, 2, 3]
channel_sum = 0
{% for ch in CHANNEL_IDS %}
  channel_sum += {{ch}}
{% end %}

puts "[53_macros] Generated read_vif0_offset: #{read_vif0_offset}"
puts "[53_macros] Generated read_gif_offset: #{read_gif_offset}"
puts "[53_macros] Compile-time unrolled sum (1+2+3): #{channel_sum}"
