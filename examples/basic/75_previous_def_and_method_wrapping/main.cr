# ==============================================================================
# Basic 75 — `previous_def` Method Wrapping & Method-Level `rescue` / `ensure`
# Section 10: Generics, Advanced Idioms & DSLs (Console-Only)
# ==============================================================================
# Reopening a class, struct, or top-level `def` can invoke the superseded
# definition via `previous_def` (with implicit argument forwarding or explicit
# transformed arguments), without infinite recursion or alias boilerplate.

class PacketEncoder
  def encode(payload : String) : String
    "RAW(#{payload})"
  end

  def checksum(seed : Int32) : Int32
    seed + 10
  end
end

# Reopen `PacketEncoder` and wrap both methods around `previous_def`
class PacketEncoder
  def encode(payload : String) : String
    "CRC[" + previous_def + "]"
  end

  def checksum(seed : Int32) : Int32
    previous_def(seed * 3) + 5
  end
end

def normalize_tag(tag : String) : String
  tag.strip
end

def normalize_tag(tag : String) : String
  "PS2::" + previous_def.upcase
end

module CleanupTracker
  @@runs = 0

  def self.record! : Nil
    @@runs += 1
  end

  def self.runs : Int32
    @@runs
  end
end

def safe_divide_metric(num : Int32, den : Int32) : Int32
  raise "zero_divisor" if den == 0
  num // den
rescue ex
  -999
ensure
  CleanupTracker.record!
end

enc = PacketEncoder.new
wrapped_payload = enc.encode("hello_vif")
wrapped_sum = enc.checksum(7) # (7 * 3 + 10) + 5 = 36
tag = normalize_tag("  eyetoy_usb  ")

ok_q = safe_divide_metric(144, 12)
err_q = safe_divide_metric(144, 0)

puts "[75_previous_def_and_method_wrapping] payload=#{wrapped_payload} checksum=#{wrapped_sum} tag=#{tag}"
puts "[75_previous_def_and_method_wrapping] rescue_ok=#{ok_q} rescue_err=#{err_q} ensure_runs=#{CleanupTracker.runs}"
