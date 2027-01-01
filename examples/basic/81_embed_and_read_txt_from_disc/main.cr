# ==============================================================================
# Basic 81 — Embedding & Reading `.txt` Files from the PS2 Optical Disc
# Section 12: PS2 Optical Disc, Storage, USB, Network & EyeToy (Console-Only)
# ==============================================================================
# Shows the two ways to embed plain `.txt` files onto a PlayStation 2 CD/DVD ISO
# and read them back at runtime on real hardware or PCSX2:
#
#   1. `embed_file("notes.txt", as: "NOTES.TXT", loose: true)`:
#      Places `NOTES.TXT;1` directly on the ISO-9660 root directory so it can be
#      opened via `File.read("cdrom0:/NOTES.TXT")`, `File.read_lines`, or
#      streamed incrementally via `File.open(...)`.
#   2. Placing files in `assets/` (or `embed_file(..., loose: false)`):
#      Packs them into the 2,048-byte sector-aligned `ASSETS.PAK` (`DISC.TOC`)
#      archive, readable transparently via `File.read("dialogue.txt")` or
#      `Citrine::FS.read_text("dialogue.txt")`.

require "citrine/fs"

NOTES_DISC_PATH = embed_file("notes.txt", as: "NOTES.TXT", loose: true)

# 1. Read the loose ISO-9660 `.txt` file directly from `cdrom0:/NOTES.TXT`
notes_raw = File.read("cdrom0:/#{NOTES_DISC_PATH}")
notes_lines = File.read_lines(NOTES_DISC_PATH)

# 2. Stream a fixed header slice from `cdrom0:/NOTES.TXT` via `File.open`
header_word = File.open("cdrom0:/#{NOTES_DISC_PATH}") do |f|
  f.read_string(7)
end

# 3. Read `assets/dialogue.txt` transparently from `ASSETS.PAK` (`DISC.TOC`)
dialogue_text = Citrine::FS.read_text("dialogue.txt")
dialogue_lines = dialogue_text.split("\n").reject(&.empty?)

puts "[81_embed_and_read_txt_from_disc] loose_path=#{NOTES_DISC_PATH} exists=#{File.exists?("cdrom0:/#{NOTES_DISC_PATH}")} bytes=#{notes_raw.bytesize}"
puts "[81_embed_and_read_txt_from_disc] header=#{header_word} line_count=#{notes_lines.size} last_line=#{notes_lines[notes_lines.size - 1]}"
puts "[81_embed_and_read_txt_from_disc] pak_dialogue_exists=#{Citrine::FS.exists?("dialogue.txt")} scenes=#{dialogue_lines.size} first=#{dialogue_lines[0]}"
