# ==============================================================================
# Basic 63 — Operator Overloading (`<<`, `>>`, `~`) & Operator-Chain Macro DSL
# Crystal 1.22 Book: Syntax and Semantics -> Macros & Custom Prefix/Infix Ops
# ==============================================================================
# Crystal parses prefix `~x` as a zero-arg `Call` (`name == "~"`) and infix
# `a << b` / `a >> b` as 1-arg `Call`s. Types can overload them for runtime DSP
# math, while macros can peel operator expression trees into compile-time graphs.

INITIAL_SIGNAL_SAMPLE = 0b0000_1111
BIAS_OFFSET           =           4
ATTENUATION_SHIFT     =           1
LOW_BYTE_MASK         =        0xFF

# === FEATURE 1: Overloading Prefix `def ~` and Infix `def <<` / `def >>` ===
struct DspSample
  getter raw : Int32

  def initialize(@raw : Int32)
  end

  # Prefix unary `~sample` inverts the low 8-bit lane
  def ~ : DspSample
    DspSample.new((@raw ^ LOW_BYTE_MASK) & LOW_BYTE_MASK)
  end

  # `sample << bias` adds a clamped DC bias offset
  def <<(bias : Int32) : DspSample
    DspSample.new((@raw + bias) & LOW_BYTE_MASK)
  end

  # `sample >> shift` attenuates the sample right by `shift` bits
  def >>(shift : Int32) : DspSample
    DspSample.new(@raw >> shift)
  end
end

# === FEATURE 2: Peeling `>>` and Unary `~` Operator AST Trees in a Macro ===
macro describe_route(expr)
  {% if expr.is_a?(Call) && expr.name == ">>" %}
    describe_route({{ expr.obj }}) + " -> " + describe_route({{ expr.args[0] }})
  {% elsif expr.is_a?(Call) && expr.name == "~" && expr.args.empty? %}
    "INVERT(" + {{ expr.obj.stringify }} + ")"
  {% else %}
    {{ expr.stringify }}
  {% end %}
end

s0 = DspSample.new(INITIAL_SIGNAL_SAMPLE)
processed = (~s0 << BIAS_OFFSET) >> ATTENUATION_SHIFT
topology = describe_route(~spu_in >> reverb_bus >> ~line_out)

puts "[63_operator_overloading_and_tilde_ast_dsl] (~15 << 4) >> 1 => #{processed.raw}"
puts "[63_operator_overloading_and_tilde_ast_dsl] Peeled AST route: #{topology}"
