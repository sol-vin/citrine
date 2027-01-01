# ==============================================================================
# Basic 78 — Declarative `overlay` & `overlays` Dynamic Code Loading (`COV1`)
# Section 11: PS2 Memory, Overlays & Coprocessors (Console-Only)
# ==============================================================================
# Compiles two separate `COV1` MIPS R5900 code overlays onto the optical disc
# via `overlays { mount ... }` and hot-swaps them into the single `0x002C0040`
# overlay slot from a pure console program—no window or graphics calls required!

require "citrine/overlay"
require "./shared_vault"

overlays do
  mount "./overlays/cipher_ovl.cr", as: "OVL/CIPHER.OVL"
  mount "./overlays/vault_ovl.cr", as: "OVL/VAULT.OVL"
end

# Allocate persistent cross-overlay state on the Tier-1 host heap before mounting overlays
# (each active overlay runs in a sandboxed Tier-2 arena & `.ovl_rodata` window reclaimed on unload).
vault = SharedVault.new(checksum: 1000)

puts "[78_overlay_and_overlays_dsl] boot active_id=#{Overlay.active_id} loaded=#{Overlay.loaded?}"

# 1. Load seed-driven `OVL/CIPHER.OVL`, step 3 times, and trigger report
ok_cipher = Overlay.load("OVL/CIPHER.OVL", 42)
cipher_bytes = Overlay.code_bytes
3.times { Overlay.step }
Overlay.draw

# 2. Hot-swap directly into typed shared-state `OVL/VAULT.OVL` (auto-runs cipher shutdown!)
ok_vault = Overlay.load("OVL/VAULT.OVL", vault)
vault_id = Overlay.active_id
2.times { Overlay.step }
Overlay.draw
mounted_name_match = (vault.last_overlay == "VAULT_OVL")
Overlay.unload

puts "[78_overlay_and_overlays_dsl] cipher_ok=#{ok_cipher} code_bytes=#{cipher_bytes} vault_ok=#{ok_vault} vault_id=#{vault_id}"
puts "[78_overlay_and_overlays_dsl] post_unload_loaded=#{Overlay.loaded?} vault_checksum=#{vault.checksum} stage_id=#{vault.last_stage_id} mounted_tag_ok=#{mounted_name_match}"
