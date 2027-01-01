# ==============================================================================
# Basic 82 — Disc `.PAK` VFS, `DISC.TOC` LBA Lookup & Raw 2048B Sector DMA
# Section 12: PS2 Optical Disc, Storage, USB, Network & EyeToy (Console-Only)
# ==============================================================================
# Demonstrates packing arbitrary files into `ASSETS.PAK` via `embed_file`,
# querying the compile-time `disc_files` manifest, resolving physical 2,048-byte
# optical disc LBA addresses via `VFS.resolve_lba`, and DMA-reading raw 2,048B
# CD/DVD sectors directly with `VFS.read_sectors`.

require "citrine/fs"

PROLOGUE_VFS = embed_file("chapters/prologue.txt", as: "docs/prologue.txt")

staged = disc_files
prologue_lba = VFS.resolve_lba(PROLOGUE_VFS)
prologue_size = VFS.last_resolved_size

# Read 1 physical 2,048-byte sector straight from `prologue_lba` on the optical disc!
sector_buf = Bytes.new(2048)
sectors_read = prologue_lba > 0 ? VFS.read_sectors(prologue_lba, 1, sector_buf) : 0
first_seven = String.build do |io|
  7.times { |i| io << sector_buf[i].chr }
end

# Parse `assets/quest_table.txt` from the VFS and sum quest XP rewards
quest_rows = Citrine::FS.read_text("quest_table.txt").split("\n").reject(&.empty?)
total_xp = 0
quest_rows.each do |row|
  cols = row.split("|")
  total_xp += cols[2].to_i if cols.size >= 3
end

puts "[82_disc_pak_vfs_and_sector_io] manifest_entries=#{staged.size} vfs_path=#{PROLOGUE_VFS} size=#{prologue_size}"
puts "[82_disc_pak_vfs_and_sector_io] lba_pos=#{prologue_lba > 0} sectors_read=#{sectors_read} sector_head=#{first_seven}"
puts "[82_disc_pak_vfs_and_sector_io] quests=#{quest_rows.size} total_xp=#{total_xp}"
