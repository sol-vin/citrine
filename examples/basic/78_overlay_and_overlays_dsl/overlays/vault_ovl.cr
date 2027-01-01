# Typed shared-state `COV1` code overlay (`OVL/VAULT.OVL`) receiving a host-heap
# `SharedVault` reference via `overlay(SharedVault) do ... end`.

require "citrine"
require "../shared_vault"

overlay(SharedVault) do
  vault_ref : SharedVault? = nil
  local_ticks = 0

  init do |vault|
    vault.visits += 1
    vault.last_stage_id = 202
    vault.last_overlay = "VAULT_OVL"
    vault_ref = vault
    local_ticks = 0
  end

  step do
    local_ticks += 1
    if v = vault_ref
      v.checksum += local_ticks * 25
    end
  end

  draw do
    if v = vault_ref
      puts "[78_overlay:vault] ticks=#{local_ticks} visits=#{v.visits} checksum=#{v.checksum}"
    end
  end

  shutdown do
    vault_ref = nil
    puts "[78_overlay:vault] shutdown clean"
  end
end
