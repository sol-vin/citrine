# ==============================================================================
# Basic 40 — Virtual and Abstract Types
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Virtual and Abstract Types
# ==============================================================================
# An `abstract class` cannot be instantiated directly and uses `abstract def` to
# require concrete subclasses to implement a shared polymorphic contract.

PCM_RAW_BYTES = 4_096
ADPCM_RATIO   =     4

# === FEATURE: `abstract class`, `abstract def`, & Polymorphic Array Dispatch ===
abstract class AudioDecoder
  abstract def decoded_bytes(compressed_bytes : Int32) : Int32
end

class PcmPassthroughDecoder < AudioDecoder
  def decoded_bytes(compressed_bytes : Int32) : Int32
    compressed_bytes
  end
end

class Spu2AdpcmDecoder < AudioDecoder
  def decoded_bytes(compressed_bytes : Int32) : Int32
    compressed_bytes * ADPCM_RATIO
  end
end

decoders = [PcmPassthroughDecoder.new, Spu2AdpcmDecoder.new] of AudioDecoder
results = decoders.map { |d| d.decoded_bytes(PCM_RAW_BYTES) }

puts "[40_virtual_and_abstract_types] Polymorphic outputs: #{results.join(", ")} bytes"
