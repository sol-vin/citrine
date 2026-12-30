# ==============================================================================
# Basic 35 — Splats and Tuples
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Splats and Tuples
# ==============================================================================
# A splat parameter `*values` packs variadic call arguments into a `Tuple`, while
# a call-site splat `*pair` unpacks a tuple's elements as positional arguments.

PACKET_A_QWC =  12
PACKET_B_QWC =  20
PACKET_C_QWC =   8
COORD_X      = 320
COORD_Y      = 224

# === FEATURE: Variadic `*args` Splat Packing & `*tuple` Call Unpacking ===
def sum_packet_qwords(*counts : Int32) : Int32
  total = 0
  counts.each { |c| total += c }
  total
end

def format_point(x : Int32, y : Int32) : String
  "(#{x}, #{y})"
end

total_qwc = sum_packet_qwords(PACKET_A_QWC, PACKET_B_QWC, PACKET_C_QWC)
center_tuple = {COORD_X, COORD_Y}
point_label = format_point(*center_tuple)

puts "[35_splats_and_tuples] Variadic splat sum: #{total_qwc} QWC"
puts "[35_splats_and_tuples] Unpacked tuple point: #{point_label}"
