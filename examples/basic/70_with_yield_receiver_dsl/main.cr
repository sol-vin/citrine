# ==============================================================================
# Basic 70 — `with ... yield` Default-Receiver Block DSLs
# Section 10: Generics, Advanced Idioms & DSLs (Console-Only)
# ==============================================================================
# `with receiver yield` sets an implicit receiver scope for unqualified method
# calls inside the yielded block while strictly preserving the caller's lexical
# `self` and `@instance_variables`.

module MathOpsDsl
  extend self

  def clamp_u8(v : Int32) : Int32
    v < 0 ? 0 : (v > 255 ? 255 : v)
  end

  def hex_byte(v : Int32) : String
    hi = "0123456789ABCDEF"[(v >> 4) & 0xF]
    lo = "0123456789ABCDEF"[v & 0xF]
    "0x#{hi}#{lo}"
  end
end

def with_math_dsl(&)
  with MathOpsDsl yield
end

class PacketDslBuilder
  def initialize
    @parts = [] of String
  end

  def header(magic : String) : Nil
    @parts << "HDR(#{magic})"
  end

  def field(key : String, val : Int32 | String) : Nil
    @parts << "#{key}=#{val}"
  end

  def section(title : String, &) : Nil
    @parts << "<#{title}>"
    with self yield
    @parts << "</#{title}>"
  end

  def finish : String
    @parts.join(" | ")
  end
end

class TelemetryController
  def initialize(@channel_prefix : String, @base_gain : Int32)
  end

  def local_scale(raw : Int32) : Int32
    raw * @base_gain
  end

  def build_manifest : String
    builder = PacketDslBuilder.new
    # Inside `with builder yield`, `header`, `section`, and `field` dispatch to
    # `builder`, while `@channel_prefix` and `local_scale(...)` resolve on `self`!
    builder.section("manifest") do
      header(@channel_prefix)
      field("scaled_power", local_scale(12))
      section("nested") do
        field("mode", "DMA_NORMAL")
      end
    end
    builder.finish
  end
end

def build_memory_text(&) : String
  io = IO::Memory.new
  with io yield
  io.to_s
end

ctrl = TelemetryController.new("PS2_IOP", 4)
manifest = ctrl.build_manifest

hex_summary = with_math_dsl do
  "#{hex_byte(clamp_u8(300))}/#{hex_byte(clamp_u8(0x7A))}"
end

streamed = build_memory_text do
  print "SIF0:"
  print "READY:"
  print 2048
end

puts "[70_with_yield_receiver_dsl] manifest=#{manifest}"
puts "[70_with_yield_receiver_dsl] module_dsl=#{hex_summary}"
puts "[70_with_yield_receiver_dsl] io_dsl=#{streamed}"
