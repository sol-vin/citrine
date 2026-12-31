# ==============================================================================
# Basic 62 — Compile-Time RPC Stub & Router Generator (`@[RPC]`)
# Crystal 1.22 Book: Syntax and Semantics -> Macros -> Practical RPC Codegen
# ==============================================================================
# Combining `macro included`, `macro finished`, `@[RPC(opcode: ...)]`, and
# `m.args` signature peeling generates both typed client packet builders and a
# zero-allocation `case` server dispatcher at compile time.

OPCODE_ADD_SCORE  = 0x10
OPCODE_MUL_COMBO  = 0x20
UNKNOWN_RPC_ERROR =   -1
PLAYER_BASE_PTS   =  250
BONUS_DELTA_PTS   =   75
COMBO_FACTOR      =    3

annotation RPC
end

# === FEATURE: Generating Typed RPC Client Packers & Server Dispatch Router ===
module RpcEndpoint
  macro included
    macro finished
      {% verbatim do %}
        {% for m in @type.methods %}
          {% if rpc = m.annotation(RPC) %}
            def pack_{{ m.name.id }}({% for a, idx in m.args %}{{ idx > 0 ? ", ".id : "".id }}{{ a.name.id }} : {{ a.restriction }}{% end %}) : Array(Int32)
              pkt = [{{ rpc[:opcode] }}] of Int32
              {% for a in m.args %}
                pkt << {{ a.name.id }}
              {% end %}
              pkt
            end
          {% end %}
        {% end %}

        def dispatch_rpc(packet : Array(Int32)) : Int32
          case packet[0]
          {% for m in @type.methods %}
            {% if rpc = m.annotation(RPC) %}
              when {{ rpc[:opcode] }}
                {{ m.name.id }}({% for a, idx in m.args %}{{ idx > 0 ? ", ".id : "".id }}packet[{{ idx + 1 }}]{% end %})
            {% end %}
          {% end %}
          else
            UNKNOWN_RPC_ERROR
          end
        end
      {% end %}
    end
  end
end

class MatchServer
  include RpcEndpoint

  @[RPC(opcode: OPCODE_ADD_SCORE)]
  def add_score(current : Int32, bonus : Int32) : Int32
    current + bonus
  end

  @[RPC(opcode: OPCODE_MUL_COMBO)]
  def apply_combo(points : Int32, multiplier : Int32) : Int32
    points * multiplier
  end
end

srv = MatchServer.new
wire_pkt_1 = srv.pack_add_score(PLAYER_BASE_PTS, BONUS_DELTA_PTS)
step_score = srv.dispatch_rpc(wire_pkt_1)
wire_pkt_2 = srv.pack_apply_combo(step_score, COMBO_FACTOR)
final_score = srv.dispatch_rpc(wire_pkt_2)

puts "[62_macro_rpc_service_generator] RPC packet 1: #{wire_pkt_1.inspect} -> #{step_score}"
puts "[62_macro_rpc_service_generator] RPC packet 2: #{wire_pkt_2.inspect} -> #{final_score}"
