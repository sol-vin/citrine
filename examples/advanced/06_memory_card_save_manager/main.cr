require "citrine"
require "citrine/io"
require "citrine/hardware/memcard"

# ==============================================================================
# Advanced 06 — Memory Card (`mc0:`) Save Data Manager (`examples/advanced/06_memory_card_save_manager`)
# ==============================================================================
# Demonstrates:
# - Live Sony 8 MB MagicGate Memory Card (`mc0:`) detection, formatting, and free-space auditing
# - Automatic Sony PS2D 964-byte `icon.sys` save directory creation via `MemoryCard.save`
# - Checksum-verified RPG party profile serialization & full Hero/Class/Level/Gold recall

SCREEN_WIDTH  = 640
SCREEN_HEIGHT = 448
TARGET_FPS    =  60
SAVE_DIR      = "BASLUS-20900"
SAVE_TITLE    = "Citrine Chronicles"

enum HeroJob
  Paladin
  Dragoon
  Chronomancer
  Shadowblade
end

HERO_NAMES = ["VALEN", "LYRA", "KAEL", "SERAPH"]

def hero_name_index(name : String) : Int32
  return 1 if name == "LYRA"
  return 2 if name == "KAEL"
  return 3 if name == "SERAPH"
  0
end

struct SaveProfile
  property occupied : Bool
  property slot_num : Int32
  property hero_name : String
  property job : HeroJob
  property level : Int32
  property gold : Int32
  property checksum : Int32

  def initialize(
    @occupied : Bool = false,
    @slot_num : Int32 = 1,
    @hero_name : String = "EMPTY",
    @job : HeroJob = HeroJob::Paladin,
    @level : Int32 = 1,
    @gold : Int32 = 0,
    @checksum : Int32 = 0,
  )
  end

  def job_name : String
    case @job
    when HeroJob::Paladin      then "PALADIN"
    when HeroJob::Dragoon      then "DRAGOON"
    when HeroJob::Chronomancer then "CHRONOMANCER"
    else                            "SHADOWBLADE"
    end
  end

  def compute_checksum : Int32
    name_hash = 0
    bi = 0
    blen = @hero_name.bytesize
    while bi < blen
      name_hash = (name_hash * 31 + @hero_name.byte_at(bi).to_i32) & 0x7FFFFF
      bi += 1
    end
    ((@slot_num * 733) + (@level * 97) + (@gold * 13) + (@job.value * 251) + (name_hash * 17)) & 0x7FFFFF
  end

  def serialize : String
    cs = compute_checksum
    "SLOT=#{@slot_num};NAME=#{@hero_name};JOB=#{@job.value};LVL=#{@level};GOLD=#{@gold};CS=#{cs}"
  end

  def self.deserialize(raw : String, fallback_slot : Int32) : SaveProfile
    fields = Hash(String, String).new
    parts = raw.split(";")
    parts.each do |kv|
      pair = kv.split("=")
      if pair.size == 2
        fields[pair[0]] = pair[1]
      end
    end
    nm = fields["NAME"]? || "VALEN"
    jb_v = (fields["JOB"]? || "0").to_i
    lvl = (fields["LVL"]? || "1").to_i
    gld = (fields["GOLD"]? || "100").to_i
    saved_cs = (fields["CS"]? || "0").to_i
    jb = case jb_v
         when 1 then HeroJob::Dragoon
         when 2 then HeroJob::Chronomancer
         when 3 then HeroJob::Shadowblade
         else        HeroJob::Paladin
         end
    prof = SaveProfile.new(true, fallback_slot, nm, jb, lvl, gld, saved_cs)
    expected = prof.compute_checksum
    prof.checksum = (saved_cs == expected) ? saved_cs : -1
    prof
  end
end

def load_all_mc_slots(slots : Array(SaveProfile)) : Int32
  loaded_cnt = 0
  idx = 0
  while idx < 3
    fname = "slot#{idx + 1}.sav"
    if MemoryCard.exists?(SAVE_DIR, fname, 0)
      if raw = MemoryCard.load(SAVE_DIR, fname, 0)
        if !raw.empty?
          slots[idx] = SaveProfile.deserialize(raw, idx + 1)
          loaded_cnt += 1
        end
      end
    end
    idx += 1
  end
  loaded_cnt
end

Citrine.init_window(SCREEN_WIDTH, SCREEN_HEIGHT, "Memory Card Save Manager - Citrine PS2")
Citrine.set_target_fps(TARGET_FPS)

BG_DARK      = Color.new(12_u8, 16_u8, 28_u8, 255_u8)
HEADER_BG    = Color.new(20_u8, 34_u8, 68_u8, 255_u8)
CARD_BG      = Color.new(18_u8, 24_u8, 40_u8, 255_u8)
SLOT_IDLE_BG = Color.new(22_u8, 28_u8, 46_u8, 255_u8)
SLOT_SEL_BG  = Color.new(34_u8, 52_u8, 88_u8, 255_u8)
BORDER_MUTED = Color.new(64_u8, 82_u8, 118_u8, 255_u8)

# Probe mc0: on startup (and re-probe once shortly after boot in case async host card insertion completes on frame 1..10)
mc_present = MemoryCard.present?(0)
mc_formatted = mc_present ? MemoryCard.formatted?(0) : false
mc_free_kb = mc_formatted ? (MemoryCard.free_bytes(0) // 1024) : 0

slots = [
  SaveProfile.new(false, 1),
  SaveProfile.new(false, 2),
  SaveProfile.new(false, 3),
]

selected_slot = 0
edit_name_idx = 0
edit_job_idx = 0
edit_level = 12
edit_gold = 1500
boot_rescan_done = mc_present

if mc_formatted
  if load_all_mc_slots(slots) > 0 && slots[0].occupied
    edit_name_idx = hero_name_index(slots[0].hero_name)
    edit_job_idx = slots[0].job.value
    edit_level = slots[0].level
    edit_gold = slots[0].gold
  end
end

status_msg = mc_present ? (mc_formatted ? "mc0: READY (#{mc_free_kb} KB FREE)" : "mc0: UNFORMATTED - PRESS TRIANGLE OR CROSS TO FORMAT & SAVE") : "NO CARD IN SLOT 1 (USING RAM MIRROR)"
status_col = mc_formatted ? Color::Green : Color::Yellow
frame_tick = 0

Citrine.main_loop do
  pad = Citrine.player(0)
  frame_tick += 1

  # Catch async memory card mount within first ~20 frames after boot
  if !boot_rescan_done && frame_tick == 12
    boot_rescan_done = true
    if MemoryCard.present?(0)
      mc_present = true
      mc_formatted = MemoryCard.formatted?(0)
      if mc_formatted
        mc_free_kb = MemoryCard.free_bytes(0) // 1024
        if load_all_mc_slots(slots) > 0 && slots[0].occupied
          edit_name_idx = hero_name_index(slots[0].hero_name)
          edit_job_idx = slots[0].job.value
          edit_level = slots[0].level
          edit_gold = slots[0].gold
        end
        status_msg = "mc0: READY (#{mc_free_kb} KB FREE)"
        status_col = Color::Green
      else
        status_msg = "mc0: UNFORMATTED - PRESS TRIANGLE OR CROSS TO FORMAT & SAVE"
        status_col = Color::Yellow
      end
    end
  end

  # Slot Selection (Up / Down)
  if pad.button_pressed?(Button::Down)
    selected_slot = (selected_slot + 1) % 3
  elsif pad.button_pressed?(Button::Up)
    selected_slot = (selected_slot + 2) % 3
  end

  # Character Builder Controls:
  # Left/Right: Cycle Hero Name | L2/R2: Cycle Job Class independently | L1/R1: Level & Gold
  if pad.button_pressed?(Button::Right)
    edit_name_idx = (edit_name_idx + 1) % HERO_NAMES.size
  elsif pad.button_pressed?(Button::Left)
    edit_name_idx = (edit_name_idx + HERO_NAMES.size - 1) % HERO_NAMES.size
  end

  if pad.button_pressed?(Button::R2)
    edit_job_idx = (edit_job_idx + 1) % 4
  elsif pad.button_pressed?(Button::L2)
    edit_job_idx = (edit_job_idx + 3) % 4
  end

  if pad.button_pressed?(Button::R1)
    edit_level = edit_level < 99 ? (edit_level + 5) : 99
    edit_gold += 750
  elsif pad.button_pressed?(Button::L1)
    edit_level = edit_level > 5 ? (edit_level - 5) : 1
    edit_gold = edit_gold > 750 ? (edit_gold - 750) : 0
  end

  # Triangle: Format mc0: (or re-scan Slot 1 & reload slots)
  if pad.button_pressed?(Button::Triangle)
    mc_present = MemoryCard.present?(0)
    if mc_present
      if !MemoryCard.formatted?(0)
        if MemoryCard.format(0)
          mc_formatted = true
          mc_free_kb = MemoryCard.free_bytes(0) // 1024
          status_msg = "FORMATTED 8 MB MAGICGATE CARD (#{mc_free_kb} KB FREE)"
          status_col = Color::Green
        else
          status_msg = "FORMAT FAILED ON mc0:"
          status_col = Color::Red
        end
      else
        mc_formatted = true
        mc_free_kb = MemoryCard.free_bytes(0) // 1024
        load_all_mc_slots(slots)
        status_msg = "mc0: VERIFIED (#{mc_free_kb} KB FREE)"
        status_col = Color::Cyan
      end
    else
      status_msg = "mc0: NOT PRESENT - RAM MIRROR ACTIVE"
      status_col = Color::Yellow
    end
    debug_puts "[MC0] #{status_msg}"
  end

  # Cross: Save active profile into selected slot (auto-formats blank mc0: if needed!)
  if pad.button_pressed?(Button::Cross)
    job_val = case edit_job_idx
              when 1 then HeroJob::Dragoon
              when 2 then HeroJob::Chronomancer
              when 3 then HeroJob::Shadowblade
              else        HeroJob::Paladin
              end
    hero_str = HERO_NAMES[edit_name_idx]
    new_prof = SaveProfile.new(true, selected_slot + 1, hero_str, job_val, edit_level, edit_gold, 0)
    new_prof.checksum = new_prof.compute_checksum
    payload = new_prof.serialize
    fname = "slot#{selected_slot + 1}.sav"

    mc_present = MemoryCard.present?(0) if !mc_present
    if mc_present && !mc_formatted
      if MemoryCard.formatted?(0) || MemoryCard.format(0)
        mc_formatted = true
      end
    end

    if mc_present && mc_formatted
      if MemoryCard.save(SAVE_DIR, fname, payload, SAVE_TITLE, 0)
        slots[selected_slot] = new_prof
        mc_free_kb = MemoryCard.free_bytes(0) // 1024
        status_msg = "SAVED mc0:/#{SAVE_DIR}/#{fname} + PS2D icon.sys! (#{hero_str})"
        status_col = Color::Green
      else
        status_msg = "WRITE ERROR ON mc0:/#{SAVE_DIR}/#{fname}"
        status_col = Color::Red
      end
    else
      slots[selected_slot] = new_prof
      status_msg = "SAVED SLOT #{selected_slot + 1} (#{hero_str}) TO RAM MIRROR (CRC #{new_prof.checksum})"
      status_col = Color::Cyan
    end
    debug_puts "[MC0] #{status_msg}"
  end

  # Square: Load & verify selected slot (restoring Hero Name, Class, Level & Gold!)
  if pad.button_pressed?(Button::Square)
    fname = "slot#{selected_slot + 1}.sav"
    mc_present = MemoryCard.present?(0) if !mc_present
    mc_formatted = MemoryCard.formatted?(0) if mc_present && !mc_formatted

    if mc_present && mc_formatted && MemoryCard.exists?(SAVE_DIR, fname, 0)
      if raw = MemoryCard.load(SAVE_DIR, fname, 0)
        loaded = SaveProfile.deserialize(raw, selected_slot + 1)
        slots[selected_slot] = loaded
        edit_name_idx = hero_name_index(loaded.hero_name)
        edit_job_idx = loaded.job.value
        edit_level = loaded.level
        edit_gold = loaded.gold
        status_msg = loaded.checksum >= 0 ? "LOADED #{fname} FROM mc0: (CRC OK) - #{loaded.hero_name}" : "CRC MISMATCH IN #{fname}!"
        status_col = loaded.checksum >= 0 ? Color::Green : Color::Red
      end
    elsif slots[selected_slot].occupied
      loaded = slots[selected_slot]
      edit_name_idx = hero_name_index(loaded.hero_name)
      edit_job_idx = loaded.job.value
      edit_level = loaded.level
      edit_gold = loaded.gold
      status_msg = "LOADED SLOT #{selected_slot + 1} (#{loaded.hero_name} - #{loaded.job_name} LV.#{loaded.level})"
      status_col = Color::Cyan
    else
      status_msg = "SLOT #{selected_slot + 1} IS EMPTY"
      status_col = Color::Yellow
    end
    debug_puts "[MC0] #{status_msg}"
  end

  # Circle: Delete selected save slot
  if pad.button_pressed?(Button::Circle)
    fname = "slot#{selected_slot + 1}.sav"
    if mc_present && mc_formatted && MemoryCard.exists?(SAVE_DIR, fname, 0)
      MemoryCard.delete(SAVE_DIR, fname, 0)
      mc_free_kb = MemoryCard.free_bytes(0) // 1024
    end
    slots[selected_slot] = SaveProfile.new(false, selected_slot + 1)
    status_msg = "DELETED SAVE SLOT #{selected_slot + 1}"
    status_col = Color::Orange
    debug_puts "[MC0] #{status_msg}"
  end

  # Render PS2 Memory Card Browser & Save Manager UI
  Citrine.begin_drawing
  Citrine.clear_background(BG_DARK)

  # Top Banner
  Citrine.draw_rectangle(0, 0, 640, 40, HEADER_BG)
  Citrine.draw_text("PS2 MEMORY CARD (mc0:) & SAVE DATA MANAGER", 20, 12, 16, Color::White)

  # Card Status Bar
  Citrine.draw_rectangle(20, 50, 600, 34, CARD_BG)
  Citrine.draw_rectangle_lines(20, 50, 600, 34, BORDER_MUTED)
  card_badge = if !mc_present
                 "SLOT 1: NO CARD (RAM MIRROR)"
               elsif !mc_formatted
                 "SLOT 1: 8MB UNFORMATTED (AUTO-FMT ON SAVE)"
               else
                 "SLOT 1: 8MB MAGICGATE (#{mc_free_kb} KB FREE)"
               end
  Citrine.draw_circle(34, 67, 5, mc_formatted ? Color::Green : Color::Yellow)
  Citrine.draw_text(card_badge, 48, 62, 10, Color::White)
  Citrine.draw_text("DIR: #{SAVE_DIR}", 444, 62, 10, Color::Cyan)

  # Left Column: 3 Save Slots
  3.times do |i|
    sy = 96 + (i * 88)
    is_sel = (i == selected_slot)
    prof = slots[i]

    Citrine.draw_rectangle(20, sy, 364, 78, is_sel ? SLOT_SEL_BG : SLOT_IDLE_BG)
    Citrine.draw_rectangle_lines(20, sy, 364, 78, is_sel ? Color::Cyan : BORDER_MUTED)

    # 3D Save Icon Emblem Preview (Sony Browser cube motif)
    icon_col = prof.occupied ? Color::Cyan : Color::DarkGray
    Citrine.draw_rectangle(32, sy + 15, 48, 48, Color::Black)
    Citrine.draw_rectangle_lines(32, sy + 15, 48, 48, icon_col)
    if prof.occupied
      Citrine.draw_triangle(56, sy + 22, 40, sy + 54, 72, sy + 54, Color::Yellow)
      Citrine.draw_circle(56, sy + 44, 6, Color::Cyan)
    else
      Citrine.draw_line(40, sy + 39, 72, sy + 39, Color::DarkGray)
    end

    Citrine.draw_text("FILE 0#{i + 1}  #{is_sel ? "<SELECTED>" : ""}", 92, sy + 12, 10, is_sel ? Color::Yellow : Color::LightGray)
    if prof.occupied
      Citrine.draw_text("#{prof.hero_name}  -  #{prof.job_name}", 92, sy + 32, 12, Color::White)
      Citrine.draw_text("LV. #{prof.level}   |   #{prof.gold} G   |   CRC #{prof.checksum}", 92, sy + 54, 10, Color::Green)
    else
      Citrine.draw_text("-- EMPTY SAVE BLOCK --", 92, sy + 36, 10, Color::Gray)
    end
  end

  # Right Column: Staging Party Editor Card
  Citrine.draw_rectangle(396, 96, 224, 254, CARD_BG)
  Citrine.draw_rectangle_lines(396, 96, 224, 254, BORDER_MUTED)
  Citrine.draw_text("PARTY STAGING EDITOR", 412, 110, 10, Color::Yellow)

  preview_job = case edit_job_idx
                when 1 then "DRAGOON"
                when 2 then "CHRONOMANCER"
                when 3 then "SHADOWBLADE"
                else        "PALADIN"
                end

  Citrine.draw_text("HERO:  < #{HERO_NAMES[edit_name_idx]} >", 412, 140, 12, Color::White)
  Citrine.draw_text("CLASS: < #{preview_job} >", 412, 168, 10, Color::Cyan)
  Citrine.draw_text("LEVEL: #{edit_level}", 412, 194, 10, Color::Green)
  Citrine.draw_text("GOLD:  #{edit_gold} G", 412, 220, 10, Color::Yellow)

  Citrine.draw_line(412, 244, 604, 244, BORDER_MUTED)
  Citrine.draw_text("LEFT/RIGHT: Hero Name", 412, 258, 10, Color::LightGray)
  Citrine.draw_text("L2 / R2:    Job Class", 412, 276, 10, Color::LightGray)
  Citrine.draw_text("L1 / R1:    Level & Gold", 412, 294, 10, Color::LightGray)
  Citrine.draw_text("PS2D ICON:  964 Bytes", 412, 320, 10, Color::Cyan)

  # Status & Controls Footer
  Citrine.draw_rectangle(20, 362, 600, 72, CARD_BG)
  Citrine.draw_rectangle_lines(20, 362, 600, 72, BORDER_MUTED)
  Citrine.draw_text(status_msg, 34, 374, 10, status_col)
  Citrine.draw_text("UP/DOWN: Select Slot   |   CROSS: Save   |   SQUARE: Load   |   CIRCLE: Delete", 34, 396, 10, Color::White)
  Citrine.draw_text("TRIANGLE: Format / Rescan mc0:   (Writes Sony MagicGate PS2D icon.sys)", 34, 414, 10, Color::LightGray)

  Citrine.end_drawing
end

Citrine.close_window
