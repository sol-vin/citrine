# ==============================================================================
# Basic 83 — PlayStation 2 Memory Card (`mc0:`) Formatting, `icon.sys` & Saves
# Section 12: PS2 Optical Disc, Storage, USB, Network & EyeToy (Console-Only)
# ==============================================================================
# Drives Sony's `rom0:SIO2MAN` + `rom0:MCMAN` + `rom0:MCSERV` IOP modules from a
# pure console program to detect a Slot 1 8 MB MagicGate Memory Card (`mc0:`),
# format it if unformatted, generate a valid 964-byte Shift-JIS `"PS2D"`
# `icon.sys`, write & verify save data, and list directory entries.

require "citrine/hardware/memcard"

SAVE_DIR  = "BASLUS-20260CITRINE"
SAVE_FILE = "profile.txt"

present = MemoryCard.present?(0)
puts "[83_memory_card_saves] slot1_present=#{present} card_type=#{MemoryCard.card_type(0)}"

if present
  unless MemoryCard.formatted?(0)
    fmt_ok = MemoryCard.format(0)
    puts "[83_memory_card_saves] formatted_new_card=#{fmt_ok}"
  end

  icon_ok = MemoryCard.write_icon_sys(0, SAVE_DIR, "Citrine Console Save")
  payload = "hero=Alchemist\nlevel=42\ngold=19800\n"
  save_ok = MemoryCard.save(0, SAVE_DIR, SAVE_FILE, payload)
  exists_ok = MemoryCard.exists?(0, SAVE_DIR, SAVE_FILE)
  reloaded = MemoryCard.load(0, SAVE_DIR, SAVE_FILE) || ""
  files = MemoryCard.list(0, SAVE_DIR)
  free_kb = MemoryCard.free_bytes(0) >> 10

  puts "[83_memory_card_saves] icon_sys=#{icon_ok} saved=#{save_ok} exists=#{exists_ok} free_kb=#{free_kb}"
  puts "[83_memory_card_saves] match=#{reloaded == payload} entries=#{files.size} first_line=#{reloaded.split("\n")[0]}"
else
  puts "[83_memory_card_saves] No Memory Card inserted in Slot 1 (mc0:) — insert Mcd001.ps2 to run live save I/O."
end
