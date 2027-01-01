# ==============================================================================
# Basic 74 — Double-Splats (`**opts`), NamedTuple Forwarding & Destructuring
# Section 10: Generics, Advanced Idioms & DSLs (Console-Only)
# ==============================================================================
# Demonstrates capturing arbitrary extra keyword arguments with `**opts`,
# forwarding `**opts` across calls, and block / multi-assign tuple unpacking.

def format_audit_line(subsystem : String, level : Int32 = 1, **opts) : String
  host = opts[:host]? || "ee"
  dma = opts[:dma]? || "none"
  "#{subsystem}[L#{level}]@#{host}(dma=#{dma},keys=#{opts.size})"
end

def forward_audit(subsystem : String, **opts) : String
  format_audit_line(subsystem, 3, **opts)
end

defaults = {host: "iop", dma: "sif1"}
line_a = format_audit_line("CDVD", level: 2, host: "mechacon", dma: "ch5", retries: "0")
line_b = forward_audit("SPU2", **defaults)

checkpoints = [{"BOOT", 10}, {"VIF1", 25}, {"GS_SYNC", 40}]
formatted_pts = checkpoints.map do |(stage, cost)|
  "#{stage}:#{cost}us"
end

first_stage, first_cost = checkpoints[0]
a, b, c = 100, 200, 300
a, b, c = c, a, b

puts "[74_double_splats_and_destructuring] line_a=#{line_a}"
puts "[74_double_splats_and_destructuring] line_b=#{line_b}"
puts "[74_double_splats_and_destructuring] unpacked=#{formatted_pts.join(",")} first=#{first_stage}@#{first_cost} rot=#{a}/#{b}/#{c}"
