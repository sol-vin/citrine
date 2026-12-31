# ==============================================================================
# Basic 60 — Compile-Time Macro Accumulators & Identifier Transforms
# Crystal 1.22 Book: Syntax and Semantics -> Macros -> Macro Expressions
# ==============================================================================
# `{% ... %}` blocks maintain compile-time variables, perform bitwise/integer
# math, accumulate arrays, and transform identifiers (`.id`, `.upcase`,
# `.camelcase`) before emitting zero-cost constants.

INITIAL_BIT_CURSOR = 1
EMPTY_BIT_MASK     = 0

# === FEATURE: Compile-Time Bitmask Accumulation & String/ID Transforms ===
macro build_dma_channel_flags(*channels)
  {% bit_cursor = INITIAL_BIT_CURSOR %}
  {% all_mask = EMPTY_BIT_MASK %}
  {% labels = [] of String %}
  {% for ch in channels %}
    DMA_{{ ch.id.upcase }}_BIT = {{ bit_cursor }}
    {% labels << ch.id.camelcase.stringify %}
    {% all_mask = all_mask | bit_cursor %}
    {% bit_cursor = bit_cursor << 1 %}
  {% end %}
  DMA_ALL_ACTIVE_MASK = {{ all_mask }}
  DMA_CHANNEL_LABELS  = {{ labels.join("/") }}
end

build_dma_channel_flags(:vif_0, :vif_1, :gif_bus, :spu_2)

active = DMA_VIF_1_BIT | DMA_GIF_BUS_BIT
puts "[60_macro_compile_time_accumulators] Channels: #{DMA_CHANNEL_LABELS}"
puts "[60_macro_compile_time_accumulators] VIF_1|GIF_BUS=#{active}, ALL=#{DMA_ALL_ACTIVE_MASK}"
