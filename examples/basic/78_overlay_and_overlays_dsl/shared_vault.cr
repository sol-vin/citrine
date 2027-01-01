# Shared persistent host-heap state object passed into typed `COV1` overlays.
class SharedVault
  property checksum : Int32
  property visits : Int32
  property last_stage_id : Int32
  property last_overlay : String

  def initialize(
    @checksum : Int32 = 100,
    @visits : Int32 = 0,
    @last_stage_id : Int32 = 0,
    @last_overlay : String = "NONE",
  )
  end
end
