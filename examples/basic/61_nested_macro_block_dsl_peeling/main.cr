# ==============================================================================
# Basic 61 — Nested Block Macro DSL & Peeling AST Nodes (`&block`)
# Crystal 1.22 Book: Syntax and Semantics -> Macros -> AST Node Inspection
# ==============================================================================
# Macros accepting `&block` receive raw Crystal AST nodes in `block.body`.
# Peeling `Expressions` and `Call` nodes recursively turns nested declarative
# DSLs into flat, zero-overhead runtime tables at compile time.

RADAR_WIDGET_COST  = 12
CLOCK_WIDGET_COST  =  5
HEALTH_WIDGET_COST =  8

# === FEATURE: Peeling Nested `do ... end` Block ASTs Across Recursive Macros ===
macro peel_ui_nodes(prefix, &block)
  {% stmts = block.body.is_a?(Expressions) ? block.body.expressions : [block.body] %}
  {% for exp in stmts %}
    {% if exp.is_a?(Call) && exp.name == "group" && exp.block %}
      peel_ui_nodes({{ prefix + "/" + exp.args[0] }}) do
        {{ exp.block.body }}
      end
    {% elsif exp.is_a?(Call) && exp.name == "leaf" %}
      UI_PATHS << {{ prefix + "/" + exp.args[0] }}
      UI_COSTS << {{ exp.args[1] }}
    {% end %}
  {% end %}
end

macro ui_hierarchy(root_name, &block)
  UI_PATHS = [] of String
  UI_COSTS = [] of Int32
  peel_ui_nodes({{ root_name }}) do
    {{ block.body }}
  end
end

ui_hierarchy("HUD") do
  group "TopBar" do
    leaf "Radar", RADAR_WIDGET_COST
    leaf "Clock", CLOCK_WIDGET_COST
  end
  group "BottomBar" do
    leaf "Health", HEALTH_WIDGET_COST
  end
end

total_cost = UI_COSTS[0] + UI_COSTS[1] + UI_COSTS[2]
puts "[61_nested_macro_block_dsl_peeling] Flattened paths: #{UI_PATHS.join(", ")}"
puts "[61_nested_macro_block_dsl_peeling] Total widget cost: #{total_cost}"
