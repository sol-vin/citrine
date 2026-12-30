# ==============================================================================
# Basic 38 — Method Visibility (`private` and `protected`)
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Visibility
# ==============================================================================
# Methods are `public` by default. `private` restricts calls to implicit `self`
# inside the instance, while `protected` permits calls between peer instances of
# the same type hierarchy.

KEY_SEED_A     = 1_200
KEY_SEED_B     = 1_200
CHECKSUM_PRIME =    31

# === FEATURE: `private` and `protected` Method Encapsulation ===
class PacketVerifier
  def initialize(@seed : Int32)
  end

  def matches_peer?(other : PacketVerifier) : Bool
    digest == other.peer_digest
  end

  protected def peer_digest : Int32
    digest
  end

  private def digest : Int32
    @seed * CHECKSUM_PRIME
  end
end

verifier_a = PacketVerifier.new(KEY_SEED_A)
verifier_b = PacketVerifier.new(KEY_SEED_B)

puts "[38_method_visibility] Peer digest match: #{verifier_a.matches_peer?(verifier_b)}"
