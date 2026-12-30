# ==============================================================================
# Basic 14 — Tuple Literal
# Crystal 1.22 Book: Syntax and Semantics -> Literals -> Tuple
# ==============================================================================
# A `Tuple` literal `{...}` is a fixed-size, immutable, stack-allocated sequence
# whose elements may each have a distinct compile-time type.

INDEX_WIDTH       = 0
INDEX_HEIGHT      = 1
INDEX_FORMAT_NAME = 2
INDEX_INTERLACED  = 3

FRAME_WIDTH_PX  = 640
FRAME_HEIGHT_PX = 448

# === FEATURE: Heterogeneous Fixed-Size `{...}` Tuple Literal ===
video_mode = {FRAME_WIDTH_PX, FRAME_HEIGHT_PX, "EDTV_480P", false}

puts "[14_tuple_literal] Tuple size: #{video_mode.size}"
puts "[14_tuple_literal] Resolution: #{video_mode[INDEX_WIDTH]}x#{video_mode[INDEX_HEIGHT]}"
puts "[14_tuple_literal] Format: #{video_mode[INDEX_FORMAT_NAME]}, interlaced=#{video_mode[INDEX_INTERLACED]}"
