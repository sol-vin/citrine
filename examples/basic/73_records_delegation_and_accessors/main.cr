# ==============================================================================
# Basic 73 — `record`, `delegate`, `def_equals_and_hash` & `?`/`!` Accessors
# Section 10: Generics, Advanced Idioms & DSLs (Console-Only)
# ==============================================================================
# Demonstrates immutable value `record`s (with `.copy_with`), `getter?` /
# `property?` / `property!` accessors, `delegate`, and `def_equals_and_hash`.

record Resolution, width : Int32, height : Int32, progressive : Bool = false

class CommandQueue
  def initialize
    @entries = [] of String
  end

  def enqueue(cmd : String) : Nil
    @entries << cmd
  end

  def pending_count : Int32
    @entries.size
  end

  def latest_command : String
    @entries.empty? ? "IDLE" : @entries[@entries.size - 1]
  end
end

class AssetKey
  getter domain : String
  getter slot : Int32

  def initialize(@domain : String, @slot : Int32, @debug_note : String = "")
  end

  # Compare equality strictly on `@domain` and `@slot` (ignoring `@debug_note`)
  def_equals_and_hash @domain, @slot
end

class SubsystemService
  property? active : Bool = false
  property! session_token : String?
  getter queue : CommandQueue

  delegate pending_count, latest_command, to: @queue

  def initialize
    @queue = CommandQueue.new
  end

  def boot!(token : String) : Nil
    @active = true
    @session_token = token
    @queue.enqueue("SYNC_GS")
    @queue.enqueue("START_DMA")
  end
end

ntsc = Resolution.new(640, 448)
edtv = ntsc.copy_with(height: 480, progressive: true)

svc = SubsystemService.new
svc.boot!("TOK_PS2_99")

k1 = AssetKey.new("VRAM", 7, "initial upload")
k2 = AssetKey.new("VRAM", 7, "cached lookup")
k3 = AssetKey.new("VRAM", 8, "next block")

puts "[73_records_delegation_and_accessors] ntsc=#{ntsc.width}x#{ntsc.height} edtv=#{edtv.width}x#{edtv.height} prog=#{edtv.progressive}"
puts "[73_records_delegation_and_accessors] active=#{svc.active?} token=#{svc.session_token} delegated=#{svc.pending_count}:#{svc.latest_command}"
puts "[73_records_delegation_and_accessors] key_eq=#{k1 == k2} key_neq=#{k1 == k3}"
