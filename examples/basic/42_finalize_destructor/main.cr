# ==============================================================================
# Basic 42 — `finalize` Destructor
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> finalize
# ==============================================================================
# Reference classes may define `def finalize`, a destructor method invoked when
# an object's lifetime ends and its memory is reclaimed.

STREAM_SLOT_ID = 7

# === FEATURE: Defining `def finalize` Cleanup Hook on a Reference Class ===
class ScratchStreamLease
  getter slot_id : Int32

  def initialize(@slot_id : Int32)
  end

  def finalize
    puts "[42_finalize_destructor] finalize invoked for stream slot ##{@slot_id}"
  end
end

lease = ScratchStreamLease.new(STREAM_SLOT_ID)
puts "[42_finalize_destructor] Active lease slot: ##{lease.slot_id}"
# Explicitly invoke `finalize` here so deterministic output appears immediately on stdout.
lease.finalize
