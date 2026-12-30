# ==============================================================================
# Basic 15 — NamedTuple Literal
# Crystal 1.22 Book: Syntax and Semantics -> Literals -> NamedTuple
# ==============================================================================
# A `NamedTuple` literal `{key: value, ...}` is a fixed, stack-allocated record
# indexed by compile-time symbol keys with zero hash-table overhead.

AUDIO_SAMPLE_RATE_HZ  = 48_000
AUDIO_CHANNELS_STEREO =      2

# === FEATURE: `{name: value}` NamedTuple Literal & Symbol-Key Indexing ===
spu2_stream_spec = {
  codec:       "SPU2_ADPCM",
  sample_rate: AUDIO_SAMPLE_RATE_HZ,
  channels:    AUDIO_CHANNELS_STEREO,
  looping:     true,
}

puts "[15_named_tuple_literal] Codec: #{spu2_stream_spec[:codec]}"
puts "[15_named_tuple_literal] Rate: #{spu2_stream_spec[:sample_rate]} Hz, Channels: #{spu2_stream_spec[:channels]}"
puts "[15_named_tuple_literal] Looping: #{spu2_stream_spec[:looping]}"
