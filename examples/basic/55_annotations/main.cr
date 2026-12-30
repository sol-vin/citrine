# ==============================================================================
# Basic 55 — Annotations (`annotation` and `@[...]`)
# Crystal 1.22 Book: Syntax and Semantics -> Annotations
# ==============================================================================
# User-defined `annotation` declarations attach structured compile-time metadata
# (`@[...]`) to types and methods without altering runtime memory layout.

ALIGNMENT_QWORD_BYTES = 16
PACKET_WORDS_COUNT    =  4

# === FEATURE: Declaring `annotation` Types & Applying `@[...]` Attributes ===
annotation DmaAligned
end

@[DmaAligned(bytes: 16, channel: "GIF")]
struct GifTagHeader
  getter qword_count : Int32

  @[DmaAligned(register_safe: true)]
  def initialize(@qword_count : Int32)
  end

  def byte_length : Int32
    @qword_count * ALIGNMENT_QWORD_BYTES
  end
end

hdr = GifTagHeader.new(PACKET_WORDS_COUNT)
puts "[55_annotations] Annotated GifTagHeader byte_length: #{hdr.byte_length} bytes"
