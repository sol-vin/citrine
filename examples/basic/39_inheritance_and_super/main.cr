# ==============================================================================
# Basic 39 — Inheritance and `super`
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Inheritance
# ==============================================================================
# A subclass inherits from a parent class using `<`. Overridden methods can call
# `super` to invoke the parent class's implementation before or after extending it.

BASE_BANDWIDTH_MB_S = 1_200
BURST_MULTIPLIER    =     2

# === FEATURE: Class Inheritance (`<`), Method Overriding, and `super` ===
class DmaChannel
  def initialize(@name : String, @rate_mb_s : Int32)
  end

  def throughput : Int32
    @rate_mb_s
  end

  def channel_label : String
    @name
  end
end

class BurstGifChannel < DmaChannel
  def throughput : Int32
    super * BURST_MULTIPLIER
  end

  def channel_label : String
    "#{super} (FAST_GIF_BURST)"
  end
end

gif_dma = BurstGifChannel.new("DMA_CH2_GIF", BASE_BANDWIDTH_MB_S)
puts "[39_inheritance_and_super] #{gif_dma.channel_label} => #{gif_dma.throughput}MB/s"
