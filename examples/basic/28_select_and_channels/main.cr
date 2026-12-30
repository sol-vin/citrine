# ==============================================================================
# Basic 28 — `select` and Channels
# Crystal 1.22 Book: Syntax and Semantics -> Control Expressions -> select
# ==============================================================================
# `Channel(T)` passes typed messages between fibers, and `select` multiplexes
# across multiple channel operations (with an optional non-blocking `else` arm
# when no channel is immediately ready).

BUFFER_CAPACITY   =   2
AUDIO_PACKET_ID   = 101
FALLBACK_EMPTY_ID =  -1

# === FEATURE: `Channel(T)` Message Passing & `select ... when ... else` ===
audio_ch = Channel(Int32).new(BUFFER_CAPACITY)
video_ch = Channel(Int32).new(BUFFER_CAPACITY)

audio_ch.send(AUDIO_PACKET_ID)

first_pick = select
when a_id = audio_ch.receive
  "audio:#{a_id}"
when v_id = video_ch.receive
  "video:#{v_id}"
else
  "idle:#{FALLBACK_EMPTY_ID}"
end

second_pick = select
when a_id = audio_ch.receive
  "audio:#{a_id}"
when v_id = video_ch.receive
  "video:#{v_id}"
else
  "idle:#{FALLBACK_EMPTY_ID}"
end

puts "[28_select_and_channels] Ready channel selected: #{first_pick}"
puts "[28_select_and_channels] Empty channels hit `else`: #{second_pick}"
