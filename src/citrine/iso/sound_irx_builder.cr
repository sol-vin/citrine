require "./sound_irx_base"
require "../mips/mips_emitter"

module Citrine
  module ISO
    class SoundIrxBuilder
      alias MipsEmitter = Citrine::MIPS::MipsEmitter
      include Citrine::MIPS

      # Builds an S.IRX ELF module embedding one or more VAG audio streams.
      # If vag_bytes is nil or smaller than a standard VAG header (48 bytes),
      # returns the base IRX unaltered.
      def self.build(vag_bytes : Bytes?, max_duration_sec : Float64 = 65.0) : Bytes
        if vag_bytes.nil? || vag_bytes.size <= 48
          build([] of Bytes, max_duration_sec)
        else
          build([vag_bytes], max_duration_sec)
        end
      end

      @@cached_silence_elf : Bytes? = nil

      private def self.build_silence_elf : Bytes
        if cached = @@cached_silence_elf
          return cached
        end
        orig_elf = SoundIrxBase.bytes
        text_off = 0x90_u32
        out_bytes = orig_elf.dup
        # PlaySound (0x170): jr $ra, nop
        out_bytes[text_off + 0x170, 4].copy_from(Bytes[0x08, 0x00, 0xE0, 0x03])
        out_bytes[text_off + 0x174, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])
        # TestThread (0x4dc): jr $ra, nop
        out_bytes[text_off + 0x4dc, 4].copy_from(Bytes[0x08, 0x00, 0xE0, 0x03])
        out_bytes[text_off + 0x4e0, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])
        # Skip thid1 (TestThread) start: at 0x0e90, branch to 0x0ea8 (b 0x0ea8, nop)
        out_bytes[text_off + 0x0e90, 4].copy_from(Bytes[0x05, 0x00, 0x00, 0x10])
        out_bytes[text_off + 0x0e94, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])
        @@cached_silence_elf = out_bytes
        out_bytes
      end

      # Multi-track builder: embeds an array of VAG audio tracks into S.IRX.
      # Calculates SPU2 sound RAM layouts, sets per-track loop flags, and
      # generates a position-independent track switching dispatcher.
      def self.build(vag_tracks : Array(Bytes), max_duration_sec : Float64 = 65.0) : Bytes
        valid_tracks = vag_tracks.select { |t| t.size > 48 }
        return build_silence_elf if valid_tracks.empty?

        orig_elf = SoundIrxBase.bytes
        text_off = 0x90_u32
        max_allowed_blocks = ((max_duration_sec * 22050.0 / 28.0) // 4).to_i * 4
        num_tracks = valid_tracks.size
        return build_silence_elf if max_allowed_blocks == 0

        target_blocks = Array(Int32).new(num_tracks)
        if num_tracks == 1
          target_blocks << max_allowed_blocks
        else
          # Intro track gets up to 7.5 seconds, remaining blocks distributed across other tracks
          t0_blocks = Math.min(((7.5 * 22050.0 / 28.0) // 4).to_i * 4, (max_allowed_blocks // 2) // 4 * 4)
          rem_blocks = max_allowed_blocks - t0_blocks
          other_blocks = ((rem_blocks // (num_tracks - 1)) // 4) * 4
          target_blocks << t0_blocks
          (num_tracks - 1).times { target_blocks << other_blocks }
        end

        spu_start_addrs = Array(UInt32).new(num_tracks)
        track_chunk_sizes = Array(UInt32).new(num_tracks)
        base_spu_addr = 0x15010_u32
        curr_spu_addr = base_spu_addr

        valid_tracks.each_with_index do |track_vag, idx|
          adpcm = track_vag[48..-1]
          avail_blocks = (adpcm.size // 16 // 4) * 4
          t_blocks = Math.min(avail_blocks, target_blocks[idx])
          t_chunk = (t_blocks * 16).to_u32
          track_chunk_sizes << t_chunk
          spu_start_addrs << curr_spu_addr
          curr_spu_addr += t_chunk
        end

        total_chunk_size = track_chunk_sizes.sum
        return build_silence_elf if total_chunk_size == 0

        track_pitches = valid_tracks.map do |tvag|
          trate = if tvag.size >= 20
                    IO::ByteFormat::BigEndian.decode(UInt32, tvag[16, 4])
                  else
                    22050_u32
                  end
          trate = 22050_u32 if trate == 0_u32
          ((trate.to_u64 * 4096_u64 + 24000_u64) // 48000_u64).to_u16
        end
        base_pitch = track_pitches.first? || 0x075A_u16

        # Create audio payload: 64-byte header + total_chunk_size bytes ADPCM
        audio_mem = IO::Memory.new(64 + total_chunk_size)
        audio_mem.write(valid_tracks.first[0..47])
        16.times { audio_mem.write_byte(0_u8) } # 16 bytes padding -> 64 bytes total header

        valid_tracks.each_with_index do |track_vag, idx|
          t_chunk = track_chunk_sizes[idx]
          next if t_chunk == 0
          adpcm_slice = track_vag[48...48 + t_chunk].dup
          t_blocks = (t_chunk // 16).to_i
          if t_blocks > 0
            last_off = (t_blocks - 1) * 16
            # Inspect the original ADPCM flag of the last block:
            # Bit 1 (0x02) indicates loop repeat (looping track).
            # If Bit 1 is clear, this is a one-shot track (e.g. startup chime) that must play once and stop.
            is_looping = (adpcm_slice[last_off + 1] & 0x02_u8) != 0_u8
            if is_looping
              # SPU2 Hardware ADPCM Loop Flags:
              # Block 0: Loop Start (0x06: Bit 2 | Bit 1)
              adpcm_slice[1] = 0x06_u8
              # Middle blocks: Loop Repeat (0x02: Bit 1)
              (1...t_blocks - 1).each do |b|
                adpcm_slice[b * 16 + 1] = 0x02_u8
              end
              # Last block: Loop End + Loop Repeat (0x03: Bit 0 | Bit 1)
              adpcm_slice[last_off + 1] = 0x03_u8
            else
              # One-shot sound (play once and stop):
              # Block 0: Normal block (0x00)
              adpcm_slice[1] = 0x00_u8
              # Middle blocks: Normal blocks (0x00)
              (1...t_blocks - 1).each do |b|
                adpcm_slice[b * 16 + 1] = 0x00_u8
              end
              # Last block: Loop End without Repeat (0x01: Bit 0 = End, Bit 1 = 0)
              # Causes SPU2 hardware to automatically key off the voice when finished!
              adpcm_slice[last_off + 1] = 0x01_u8
            end
          end
          audio_mem.write(adpcm_slice)
        end

        audio_data = audio_mem.to_slice.dup

        orig_data_end = 0x1870_u32
        target_audio_offset = 0x1990_u32
        pad_size = target_audio_offset - orig_data_end # 288 bytes (0x120)
        shift = pad_size + audio_data.size.to_u32

        new_elf_mem = IO::Memory.new(orig_elf.size + shift)
        # 1. Write everything up to 0x1870
        new_elf_mem.write(orig_elf[0...orig_data_end])
        # 2. Write padding zeroes up to 0x1990
        pad_size.times { new_elf_mem.write_byte(0_u8) }
        # 3. Write audio data
        new_elf_mem.write(audio_data)
        # 4. Write remaining sections (.mdebug, .shstrtab, .rel.text, .rel.rodata, .symtab, .strtab)
        new_elf_mem.write(orig_elf[orig_data_end..-1])

        out_bytes = new_elf_mem.to_slice.dup

        # 1. Update Program Header 1 (PT_LOAD) at offset 0x54:
        ph1_off = 0x54_u32
        new_p_filesz = 0x1900_u32 + audio_data.size.to_u32
        new_p_memsz = new_p_filesz
        IO::ByteFormat::LittleEndian.encode(new_p_filesz, out_bytes[ph1_off + 16, 4])
        IO::ByteFormat::LittleEndian.encode(new_p_memsz, out_bytes[ph1_off + 20, 4])

        # 2. Update e_shoff in ELF Header (at offset 0x20):
        orig_shoff = IO::ByteFormat::LittleEndian.decode(UInt32, orig_elf[0x20, 4])
        new_shoff = orig_shoff + shift
        IO::ByteFormat::LittleEndian.encode(new_shoff, out_bytes[0x20, 4])

        # 3. Update Section Headers and Clear Overwritten Relocations:
        e_shentsize = 40_u32
        rel_text_sh_off = 0_u32
        rel_text_size = 0_u32

        13.times do |i|
          hdr = new_shoff + i.to_u32 * e_shentsize
          sh_offset = IO::ByteFormat::LittleEndian.decode(UInt32, out_bytes[hdr + 0x10, 4])
          sh_size = IO::ByteFormat::LittleEndian.decode(UInt32, out_bytes[hdr + 0x14, 4])
          sh_type = IO::ByteFormat::LittleEndian.decode(UInt32, out_bytes[hdr + 0x04, 4])
          sh_info = IO::ByteFormat::LittleEndian.decode(UInt32, out_bytes[hdr + 0x1C, 4])
          if sh_offset >= orig_data_end
            sh_offset += shift
            IO::ByteFormat::LittleEndian.encode(sh_offset, out_bytes[hdr + 0x10, 4])
          end
          if sh_type == 9_u32 && sh_info == 2_u32 # SHT_REL targeting .text (section 2)
            rel_text_sh_off = sh_offset
            rel_text_size = sh_size
          end
        end

        # Zero out old relocations in .rel.text that fall in our patched dispatcher range (0x4dc..0x0c54),
        # auto-play / hooks (0x0c64..0x0c78, 0x0c90..0x0cc0), and startup hook (0x0d90..0x0da0)
        if rel_text_sh_off > 0
          (rel_text_size // 8).times do |ri|
            r_off = rel_text_sh_off + ri * 8
            r_offset = IO::ByteFormat::LittleEndian.decode(UInt32, out_bytes[r_off, 4])
            if (r_offset >= 0x4dc && r_offset < 0x0c54) ||
               (r_offset >= 0x0c64 && r_offset < 0x0c78) ||
               (r_offset >= 0x0c90 && r_offset < 0x0cc0) ||
               (r_offset >= 0x0d90 && r_offset <= 0x0da0)
              IO::ByteFormat::LittleEndian.encode(0_u32, out_bytes[r_off + 4, 4]) # r_info = R_MIPS_NONE (0)
            end
          end
        end

        # 4. Patch instructions in .text (file offset 0x90):
        # Disable thid1 creation in startup: sw zero, 56(sp); nop; nop
        out_bytes[text_off + 0x0d94, 4].copy_from(Bytes[0x38, 0x00, 0xA0, 0xAF])
        out_bytes[text_off + 0x0d98, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])
        out_bytes[text_off + 0x0d9c, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])
        # Skip thid1 start: at 0x0e90, branch to 0x0ea8 (b 0x0ea8, nop)
        out_bytes[text_off + 0x0e90, 4].copy_from(Bytes[0x05, 0x00, 0x00, 0x10])
        out_bytes[text_off + 0x0e94, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])

        # Patch PlaySound: point wavBuffer to 0x1900
        out_bytes[text_off + 0x194, 4].copy_from(Bytes[0x00, 0x19, 0x42, 0x24]) # addiu v0, v0, 0x1900

        # Patch 32-bit transfer size (total across all tracks):
        hi_size = (total_chunk_size >> 16).to_u16
        lo_size = (total_chunk_size & 0xFFFF).to_u16

        lui_at = (0x0F_u32 << 26) | (1_u32 << 16) | hi_size.to_u32
        ori_at = (0x0D_u32 << 26) | (1_u32 << 21) | (1_u32 << 16) | lo_size.to_u32
        sw_at = (0x2B_u32 << 26) | (29_u32 << 21) | (1_u32 << 16) | 0x10_u32

        IO::ByteFormat::LittleEndian.encode(lui_at, out_bytes[text_off + 0x268, 4])
        out_bytes[text_off + 0x26c, 4].copy_from(Bytes[0x40, 0x00, 0x62, 0x24]) # addiu v0, v1, 0x40
        IO::ByteFormat::LittleEndian.encode(ori_at, out_bytes[text_off + 0x270, 4])
        IO::ByteFormat::LittleEndian.encode(sw_at, out_bytes[text_off + 0x274, 4])

        # Patch voice volumes in PlaySound at 0x20c and 0x22c to 0x2000 (comfortable level)
        out_bytes[text_off + 0x20c, 4].copy_from(Bytes[0x00, 0x20, 0x05, 0x24])
        out_bytes[text_off + 0x22c, 4].copy_from(Bytes[0x00, 0x20, 0x05, 0x24])

        # Patch pitch at .text+0x434: li a1, base_pitch (dynamic sample rate pitch on 48.0 kHz SPU2 core)
        out_bytes[text_off + 0x434, 4].copy_from(Bytes[
          (base_pitch & 0xFF).to_u8,
          ((base_pitch >> 8) & 0xFF).to_u8,
          0x05_u8,
          0x24_u8,
        ])

        # Multi-mode position-independent sound dispatcher at .text+0x4dc:
        # Dispatches SoundMode (passed in v0 from SoundHandler):
        #   0 = Stop (calls StopSound)
        #   1 = Play (calls PlaySound on first run, or plays track 0)
        #   2 = Pause (sets voice 0 pitch to 0, silences volumes)
        #   3 = Resume (restores voice 0 pitch to 0x075A, restores volumes)
        #   4 = Fast Forward (sets voice 0 pitch to 0x1600 [3x speed])
        #   5 = Normal Speed (sets voice 0 pitch to 0x075A [1x speed])
        #   0x0100..0x0FFF = Play Track N (where N = v0 & 0xFF)
        #   0x1000..0x10FF = Set Volume (cur_vol = (mode & 0xFF) << 6, sets master and voice volumes)
        disp = MipsEmitter.new(0x000004dc_u32)

        disp.label("disp_start")
        disp.addiu(SP, SP, -32)
        disp.sw(RA, 28, SP)
        disp.sw(S0, 24, SP)
        disp.sw(S1, 20, SP)
        disp.sw(S2, 16, SP)

        # Position-independent module base calculation:
        disp.bal("get_base")
        disp.nop
        disp.label("get_base")
        disp.addiu(S0, RA, -disp.labels["get_base"].to_i32)

        # Check if wavBuffer (0x17D0) is initialized. If 0, must call PlaySound first
        disp.lw(T1, 0x17D0, S0)
        disp.bnez(T1, "chk_cmds")
        disp.nop

        # Initial PlaySound call (DMA transfer of all audio tracks to SPU2):
        disp.addiu(T8, S0, 0x0170) # PlaySound
        disp.jalr(T8)
        disp.nop
        disp.ori(S1, ZERO, 0x2000)
        disp.sw(S1, 0x17D8, S0)
        disp.beq(ZERO, ZERO, "apply_vols")
        disp.nop

        disp.label("chk_cmds")

        # Case 0: Stop (v0 == 0)
        disp.bnez(V0, "chk_pause")
        disp.nop
        disp.addiu(T9, S0, 0x0F14) # sceSdSetSwitch
        disp.ori(A0, ZERO, 0x1600) # SD_S_KOFF
        disp.ori(A1, ZERO, 1)      # Voice 0
        disp.jalr(T9)
        disp.nop
        disp.move(S1, ZERO)
        disp.beq(ZERO, ZERO, "apply_vols")
        disp.nop

        # Case 2: Pause (v0 == 2)
        disp.label("chk_pause")
        disp.ori(T1, ZERO, 2)
        disp.bne(V0, T1, "chk_resume")
        disp.nop
        disp.addiu(T9, S0, 0x0F0C)
        disp.ori(A0, ZERO, 0x0200) # SD_VP_PITCH Voice 0 = 0
        disp.move(A1, ZERO)
        disp.jalr(T9)
        disp.nop
        disp.move(S1, ZERO)
        disp.beq(ZERO, ZERO, "apply_vols")
        disp.nop

        # Case 3: Resume (v0 == 3)
        disp.label("chk_resume")
        disp.ori(T1, ZERO, 3)
        disp.bne(V0, T1, "chk_ff")
        disp.nop
        disp.addiu(T9, S0, 0x0F0C)
        disp.ori(A0, ZERO, 0x0200) # SD_VP_PITCH Voice 0
        disp.ori(A1, ZERO, base_pitch.to_i32)
        disp.jalr(T9)
        disp.nop
        disp.lw(S1, 0x17D8, S0)
        disp.bnez(S1, "apply_vols")
        disp.nop
        disp.ori(S1, ZERO, 0x2000)
        disp.beq(ZERO, ZERO, "apply_vols")
        disp.nop

        # Case 4: Fast Forward (v0 == 4)
        disp.label("chk_ff")
        disp.ori(T1, ZERO, 4)
        disp.bne(V0, T1, "chk_norm")
        disp.nop
        disp.addiu(T9, S0, 0x0F0C)
        disp.ori(A0, ZERO, 0x0200) # SD_VP_PITCH Voice 0
        disp.ori(A1, ZERO, 0x1600) # 3x speed pitch
        disp.jalr(T9)
        disp.nop
        disp.beq(ZERO, ZERO, "disp_exit")
        disp.nop

        # Case 5: Normal Speed (v0 == 5)
        disp.label("chk_norm")
        disp.ori(T1, ZERO, 5)
        disp.bne(V0, T1, "chk_vol")
        disp.nop
        disp.addiu(T9, S0, 0x0F0C)
        disp.ori(A0, ZERO, 0x0200)            # SD_VP_PITCH Voice 0
        disp.ori(A1, ZERO, base_pitch.to_i32) # 1.0x speed pitch
        disp.jalr(T9)
        disp.nop
        disp.beq(ZERO, ZERO, "disp_exit")
        disp.nop

        # Case 6: Set Volume (v0 >= 0x1000)
        disp.label("chk_vol")
        disp.srl(T1, V0, 12)
        disp.ori(T2, ZERO, 1)
        disp.bne(T1, T2, "chk_play")
        disp.nop
        disp.andi(S1, V0, 0xFF)
        disp.sll(S1, S1, 6) # scale 0..255 -> 0..16320
        disp.sw(S1, 0x17D8, S0)
        disp.beq(ZERO, ZERO, "apply_vols")
        disp.nop

        # Case 1: Play Track 0 (v0 == 1)
        disp.label("chk_play")
        disp.ori(T1, ZERO, 1)
        disp.bne(V0, T1, "chk_play_track")
        disp.nop
        disp.move(T1, ZERO) # track 0
        disp.beq(ZERO, ZERO, "do_play_track")
        disp.nop

        # Case 7: Play Track N (v0 in 0x0100..0x0FFF)
        disp.label("chk_play_track")
        disp.srl(T1, V0, 8)
        disp.ori(T2, ZERO, 1)
        disp.bne(T1, T2, "disp_exit")
        disp.nop
        disp.andi(T1, V0, 0xFF) # track_idx = v0 & 0xFF

        disp.label("do_play_track")
        # Bounds check track_idx < num_tracks
        disp.sltiu(T2, T1, num_tracks)
        disp.bnez(T2, "trk_in_range")
        disp.nop
        disp.move(T1, ZERO)
        disp.label("trk_in_range")

        # Load SPU2 address and pitch from embedded table using position-independent bal:
        disp.bal("load_spu_table_done")
        disp.nop
        disp.label("spu_track_table")
        spu_start_addrs.each_with_index do |saddr, i|
          disp.emit(saddr)
          disp.emit(track_pitches[i].to_u32)
        end
        disp.label("load_spu_table_done")
        # RA points to spu_track_table
        disp.sll(T3, T1, 3) # track_idx * 8
        disp.addu(T2, RA, T3)
        disp.lw(S2, 0, T2) # S2 = spu_start_addrs[track_idx]
        disp.lw(T3, 4, T2) # T3 = track_pitches[track_idx]

        # 1. Key Off Voice 0
        disp.addiu(T9, S0, 0x0F14) # sceSdSetSwitch
        disp.ori(A0, ZERO, 0x1600) # SD_S_KOFF Voice 0
        disp.ori(A1, ZERO, 1)      # bit 0 = Voice 0
        disp.jalr(T9)
        disp.nop

        # 2. CLEAR Key Off on Voice 0 (MANDATORY so KON can take effect)
        disp.addiu(T9, S0, 0x0F14) # sceSdSetSwitch
        disp.ori(A0, ZERO, 0x1600) # SD_S_KOFF Voice 0
        disp.move(A1, ZERO)        # 0
        disp.jalr(T9)
        disp.nop

        # 3. Set Voice 0 Start Address (SSA = 0x2040) to S2
        disp.addiu(T9, S0, 0x0F1C) # sceSdSetAddr
        disp.ori(A0, ZERO, 0x2040) # SD_VA_SSA Voice 0
        disp.move(A1, S2)
        disp.jalr(T9)
        disp.nop

        # 4. Set Voice 0 Loop Address (LSA = 0x2060) to S2
        disp.addiu(T9, S0, 0x0F1C) # sceSdSetAddr
        disp.ori(A0, ZERO, 0x2060) # SD_VA_LSA Voice 0
        disp.move(A1, S2)
        disp.jalr(T9)
        disp.nop

        # 5. Set Voice 0 Pitch to track pitch
        disp.addiu(T9, S0, 0x0F0C) # sceSdSetParam
        disp.ori(A0, ZERO, 0x0200) # SD_VP_PITCH Voice 0
        disp.move(A1, T3)          # dynamic track pitch
        disp.jalr(T9)
        disp.nop

        # 6. Key On Voice 0 (KON = 0x1500)
        disp.addiu(T9, S0, 0x0F14) # sceSdSetSwitch
        disp.ori(A0, ZERO, 0x1500) # SD_S_KON
        disp.ori(A1, ZERO, 1)      # bit 0 = Voice 0
        disp.jalr(T9)
        disp.nop

        # 5. Restore volume
        disp.lw(S1, 0x17D8, S0)
        disp.bnez(S1, "apply_vols")
        disp.nop
        disp.ori(S1, ZERO, 0x2000)
        disp.sw(S1, 0x17D8, S0)

        # Set 4 volumes to S1
        disp.label("apply_vols")
        disp.addiu(T9, S0, 0x0F0C)
        disp.ori(A0, ZERO, 0x0000) # Voice 0 Vol Left
        disp.move(A1, S1)
        disp.jalr(T9); disp.nop

        disp.addiu(T9, S0, 0x0F0C)
        disp.ori(A0, ZERO, 0x0100) # Voice 0 Vol Right
        disp.move(A1, S1)
        disp.jalr(T9); disp.nop

        disp.addiu(T9, S0, 0x0F0C)
        disp.ori(A0, ZERO, 0x0980) # Master Vol Left
        disp.move(A1, S1)
        disp.jalr(T9); disp.nop

        disp.addiu(T9, S0, 0x0F0C)
        disp.ori(A0, ZERO, 0x0A80) # Master Vol Right
        disp.move(A1, S1)
        disp.jalr(T9); disp.nop

        # Exit and return to SoundThread
        disp.label("disp_exit")
        disp.lw(S2, 16, SP)
        disp.lw(S1, 20, SP)
        disp.lw(S0, 24, SP)
        disp.lw(RA, 28, SP)
        disp.addiu(SP, SP, 32)
        disp.jr(RA)
        disp.nop

        disp.resolve!

        disp_bytes = disp.to_slice
        out_bytes[text_off + 0x4dc, disp_bytes.size].copy_from(disp_bytes)

        # Auto-play on IRX boot at 0x0c64:
        # 0x0c64: ori v0, zero, 1      # v0 = 1 (Play)
        # 0x0c68: bal 0x04dc           # call dispatcher at 0x4dc (0x0411FE1C)
        # 0x0c6c: nop
        # 0x0c70: b 0x0c78             # branch to WaitSema loop (0x10000001)
        # 0x0c74: nop
        out_bytes[text_off + 0x0c64, 4].copy_from(Bytes[0x01, 0x00, 0x02, 0x34])
        out_bytes[text_off + 0x0c68, 4].copy_from(Bytes[0x1C, 0xFE, 0x11, 0x04])
        out_bytes[text_off + 0x0c6c, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])
        out_bytes[text_off + 0x0c70, 4].copy_from(Bytes[0x01, 0x00, 0x00, 0x10])
        out_bytes[text_off + 0x0c74, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])

        # Hook SoundThread at 0xc90 via bal to 0x4dc:
        # 0x0c90: bal 0x4dc (0x0411FE12)
        # 0x0c94: nop
        # 0x0c98: b 0x0c78 (0x1000FFF7)
        # 0x0c9c: nop
        out_bytes[text_off + 0xc90, 4].copy_from(Bytes[0x12, 0xFE, 0x11, 0x04])
        out_bytes[text_off + 0xc94, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])
        out_bytes[text_off + 0xc98, 4].copy_from(Bytes[0xF7, 0xFF, 0x00, 0x10])
        out_bytes[text_off + 0xc9c, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])

        out_bytes
      end

      record TrackInfo,
        lba : UInt32,
        bank_count : UInt32,
        pitch_reg : UInt16 = 0x0000_u16,
        flags : UInt16 = 0x0001_u16

      # Builds a true disc-streaming S.IRX ELF module.
      # Streams CD audio tracks directly from optical disc into SPU2 sound RAM
      # using double-buffered ping-pong banks (0x15000 and 0x19000).
      def self.build_streaming(track_table : Array(TrackInfo), startup_vag : Bytes? = nil) : Bytes
        orig_elf = SoundIrxBase.bytes
        text_off = 0x90_u32
        orig_data_end = 0x1870_u32

        audio_data = nil
        total_chunk_size = 0_u32
        base_pitch = 0x075A_u16
        if startup_vag && startup_vag.size > 48
          adpcm_slice = startup_vag[48..-1].dup
          t_chunk = adpcm_slice.size
          t_blocks = (t_chunk // 16).to_i
          if t_blocks > 0
            last_off = (t_blocks - 1) * 16
            adpcm_slice[1] = 0x00_u8
            (1...t_blocks - 1).each do |b|
              adpcm_slice[b * 16 + 1] = 0x00_u8
            end
            adpcm_slice[last_off + 1] = 0x01_u8
          end

          audio_mem = IO::Memory.new(64 + t_chunk)
          audio_mem.write(startup_vag[0..47])
          16.times { audio_mem.write_byte(0_u8) }
          audio_mem.write(adpcm_slice)
          audio_data = audio_mem.to_slice.dup

          total_chunk_size = t_chunk.to_u32
          target_mem_end = 0x6000_u32 + audio_data.size.to_u32

          srate = if startup_vag.size >= 20
                    IO::ByteFormat::BigEndian.decode(UInt32, startup_vag[16, 4])
                  else
                    22050_u32
                  end
          srate = 22050_u32 if srate == 0_u32
          base_pitch = ((srate.to_u64 * 4096_u64 + 24000_u64) // 48000_u64).clamp(0_u64, 0x3FFF_u64).to_u16
        else
          # Expand loaded ELF memory size up to virtual 0x6000 (file offset 0x6090)
          # to accommodate 16KB staging buffer at 0x1A00..0x5A00 and state variables
          target_mem_end = 0x6000_u32
        end

        target_file_data_end = target_mem_end + text_off
        shift = target_file_data_end - orig_data_end
        new_elf_mem = IO::Memory.new(orig_elf.size + shift)
        new_elf_mem.write(orig_elf[0...orig_data_end])
        shift.times { new_elf_mem.write_byte(0_u8) }
        new_elf_mem.write(orig_elf[orig_data_end..-1])
        base_elf = new_elf_mem.to_slice.dup

        if audio_data
          base_elf[text_off + 0x6000, audio_data.size].copy_from(audio_data)
        end

        # Update Program Header 1 (p_filesz and p_memsz)
        ph1_off = 0x54_u32
        new_p_filesz = target_mem_end
        new_p_memsz = target_mem_end + 0xc8_u32 # include bss
        IO::ByteFormat::LittleEndian.encode(new_p_filesz, base_elf[ph1_off + 16, 4])
        IO::ByteFormat::LittleEndian.encode(new_p_memsz, base_elf[ph1_off + 20, 4])

        # CRITICAL: Update .iopmod data_size (offset 0x74 + 16)
        # Sony LOADCORE allocates memory for the module using: text_size + data_size + bss_size from .iopmod!
        # .text ends at 0x10d0; .data extends up to target_mem_end (0x6000).
        new_data_size = target_mem_end - 0x10d0_u32 # 0x4f30
        IO::ByteFormat::LittleEndian.encode(new_data_size, base_elf[0x74 + 16, 4])

        # Update e_shoff
        orig_shoff = IO::ByteFormat::LittleEndian.decode(UInt32, orig_elf[0x20, 4])
        new_shoff = orig_shoff + shift
        IO::ByteFormat::LittleEndian.encode(new_shoff, base_elf[0x20, 4])

        # Update section headers
        rel_text_sh_off = 0_u32
        rel_text_size = 0_u32

        13.times do |i|
          hdr = new_shoff + i.to_u32 * 40_u32
          sh_offset = IO::ByteFormat::LittleEndian.decode(UInt32, base_elf[hdr + 0x10, 4])
          sh_size = IO::ByteFormat::LittleEndian.decode(UInt32, base_elf[hdr + 0x14, 4])
          sh_type = IO::ByteFormat::LittleEndian.decode(UInt32, base_elf[hdr + 0x04, 4])
          sh_info = IO::ByteFormat::LittleEndian.decode(UInt32, base_elf[hdr + 0x1C, 4])
          if i == 6 # Section 6 is .data (virtual 0x12e0 up to target_mem_end 0x6000)
            IO::ByteFormat::LittleEndian.encode(target_mem_end - 0x12e0_u32, base_elf[hdr + 0x14, 4])
          end
          if sh_offset >= orig_data_end
            sh_offset += shift
            IO::ByteFormat::LittleEndian.encode(sh_offset, base_elf[hdr + 0x10, 4])
          end
          if sh_type == 9_u32 && sh_info == 2_u32 # SHT_REL targeting .text
            rel_text_sh_off = sh_offset
            rel_text_size = sh_size
          end
        end

        # Clear relocations in patched ranges
        if rel_text_sh_off > 0
          (rel_text_size // 8).times do |ri|
            r_off = rel_text_sh_off + ri * 8
            r_offset = IO::ByteFormat::LittleEndian.decode(UInt32, base_elf[r_off, 4])
            if (r_offset >= 0x4dc && r_offset < 0x0c54) ||
               (r_offset >= 0x0c64 && r_offset < 0x0c78) ||
               (r_offset >= 0x0c90 && r_offset < 0x0cc0) ||
               (r_offset >= 0x0cd4 && r_offset < 0x0d34) ||
               (r_offset >= 0x0d90 && r_offset <= 0x0da0)
              IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[r_off + 4, 4])
            end
          end
        end

        # Disable thid1 creation in startup: sw zero, 56(sp); nop; nop
        base_elf[text_off + 0x0d94, 4].copy_from(Bytes[0x38, 0x00, 0xA0, 0xAF])
        base_elf[text_off + 0x0d98, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])
        base_elf[text_off + 0x0d9c, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])
        # Skip thid1 start: at 0x0e90, branch to 0x0ea8 (b 0x0ea8, nop)
        base_elf[text_off + 0x0e90, 4].copy_from(Bytes[0x05, 0x00, 0x00, 0x10])
        base_elf[text_off + 0x0e94, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])

        # Note: libsd stub 4 at 0x0F24 is already sceSdGetAddr (ordinal 10) in original SoundIrxBase

        # Emit SIF Command Handler (SoundHandler) with FIFO ring buffer at 0x0cd4:
        sh = MipsEmitter.new(0x00000cd4_u32)
        sh.move(T9, RA) # Save RA in scratch T9
        sh.bal("sh_get_base")
        sh.nop
        sh.label("sh_get_base")
        sh.addiu(T0, RA, -0x0ce0) # T0 = module_base (bal at 0x0cd8 + 8 = 0x0ce0)
        sh.move(RA, T9)           # Restore RA

        sh.lw(T1, 12, A0) # T1 = incoming cmd from packet->opt (offset 12)
        # Do NOT write 0x17d4 here — writing both FIFO and 0x17d4 caused every command to execute twice!

        # 64-word Command FIFO at module_base + 0x5a00:
        # 0x5a00: head (0..63)
        # 0x5a04: tail (0..63)
        # 0x5a10..0x5b0f: ring_buffer (64 words = 256 bytes, well below 0x6000 wavBuffer)
        sh.lw(T2, 0x5a00, T0) # T2 = head
        sh.lw(T3, 0x5a04, T0) # T3 = tail

        # next_head = (head + 1) & 63
        sh.addiu(T4, T2, 1)
        sh.andi(T4, T4, 63)

        # If next_head == tail (FIFO full), drop command
        sh.beq(T4, T3, "sh_done")
        sh.nop

        # Write command: buffer[head] = cmd
        sh.sll(T5, T2, 2) # head * 4
        sh.addiu(T5, T5, 0x5a10)
        sh.addu(T5, T0, T5) # &buffer[head]
        sh.sw(T1, 0, T5)

        # Advance head: head = next_head
        sh.sw(T4, 0x5a00, T0)

        sh.label("sh_done")
        sh.move(V0, ZERO) # Return 0 (success)
        sh.jr(RA)
        sh.nop
        sh.resolve!
        sh_bytes = sh.to_slice
        base_elf[text_off + 0x0cd4, sh_bytes.size].copy_from(sh_bytes)
        pad_size = 0x0d34 - (0x0cd4 + sh_bytes.size)
        if pad_size > 0
          base_elf[text_off + 0x0cd4 + sh_bytes.size, pad_size].fill(0_u8)
        end

        # Add cdvdman import table at 0x0bd0 (giving 0x4dc..0x0bd0 = 1,780 bytes for engine code)
        pos = text_off + 0x0bd0
        IO::ByteFormat::LittleEndian.encode(0x41e00000_u32, base_elf[pos, 4])
        IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[pos + 4, 4])
        IO::ByteFormat::LittleEndian.encode(0x0101_u16, base_elf[pos + 8, 2])
        IO::ByteFormat::LittleEndian.encode(0_u16, base_elf[pos + 10, 2])
        "cdvdman\0".to_slice.copy_to(base_elf[pos + 12, 8])

        # Stub 0 (0x0be4): sceCdRead (ordinal 6)
        IO::ByteFormat::LittleEndian.encode(0x03e00008_u32, base_elf[pos + 20, 4]) # jr $ra
        IO::ByteFormat::LittleEndian.encode(0x24000006_u32, base_elf[pos + 24, 4]) # addiu $zero, $zero, 6

        # Stub 1 (0x0bec): sceCdSync (ordinal 11 = 0x000b)
        IO::ByteFormat::LittleEndian.encode(0x03e00008_u32, base_elf[pos + 28, 4]) # jr $ra
        IO::ByteFormat::LittleEndian.encode(0x2400000b_u32, base_elf[pos + 32, 4]) # addiu $zero, $zero, 11

        # Stub 2 (0x0bf4): sceCdSeek (ordinal 7)
        IO::ByteFormat::LittleEndian.encode(0x03e00008_u32, base_elf[pos + 36, 4]) # jr $ra
        IO::ByteFormat::LittleEndian.encode(0x24000007_u32, base_elf[pos + 40, 4]) # addiu $zero, $zero, 7

        # Terminator:
        IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[pos + 44, 4])
        IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[pos + 48, 4])

        # Store 4-byte sceCdRMode struct at 0x0c04: { trycount=5, spindlctrl=0, datapattern=0, pad=0 }
        IO::ByteFormat::LittleEndian.encode(0x00000005_u32, base_elf[pos + 52, 4])

        # Patch vblank import table at 0x10a0 to import thbase DelayThread (ordinal 33 = 0x21)
        vblank_tbl = text_off + 0x10a0
        "thbase\0\0".to_slice.copy_to(base_elf[vblank_tbl + 12, 8])
        # Stub 0 (0x10b4): DelayThread (ordinal 33)
        IO::ByteFormat::LittleEndian.encode(0x03e00008_u32, base_elf[vblank_tbl + 20, 4]) # jr $ra
        IO::ByteFormat::LittleEndian.encode(0x24000021_u32, base_elf[vblank_tbl + 24, 4]) # addiu $zero, $zero, 33
        # Terminator at 0x10bc:
        IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[vblank_tbl + 28, 4])
        IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[vblank_tbl + 32, 4])

        # Initialize SoundMode at 0x17d4 to 0xFFFFFFFF (idle / no pending command)
        IO::ByteFormat::LittleEndian.encode(0xFFFFFFFF_u32, base_elf[text_off + 0x17d4, 4])

        # Initialize 64-word Command FIFO at 0x5a00:
        IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[text_off + 0x5a00, 4]) # head = 0
        IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[text_off + 0x5a04, 4]) # tail = 0
        64.times do |fi|
          IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[text_off + 0x5a10 + fi * 4, 4])
        end

        # Clamp static track table at 0x1920..0x1987 to 13 slots (Slot 13 at 0x1988 is reserved for dynamic LBA streams,
        # 0x1990..0x19FF holds format strings, and 0x1A00..0x59FF is the 16 KB ADPCM staging buffer!)
        static_track_count = Math.min(track_table.size, 13)
        IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[text_off + 0x1900, 4])                     # cur_track
        IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[text_off + 0x1904, 4])                     # cur_bank_idx
        IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[text_off + 0x1908, 4])                     # next_refill_bank (0=Bank A, 1=Bank B)
        IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[text_off + 0x190C, 4])                     # play_state
        IO::ByteFormat::LittleEndian.encode(0x2000_u32, base_elf[text_off + 0x1910, 4])                # cur_vol
        IO::ByteFormat::LittleEndian.encode(static_track_count.to_u32, base_elf[text_off + 0x1914, 4]) # total_tracks
        IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[text_off + 0x1918, 4])                     # timer_accum_ms
        IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[text_off + 0x191C, 4])                     # pending_dyn_banks

        # Store 6 Master/Broadcast volume register IDs in .data at 0x18E0..0x18EB (zero code bytes!):
        [0x0980_u16, 0x0a80_u16, 0x0f81_u16, 0x1081_u16, 0x0981_u16, 0x0a81_u16].each_with_index do |mreg, mi|
          IO::ByteFormat::LittleEndian.encode(mreg, base_elf[text_off + 0x18E0 + mi * 2, 2])
        end

        # Initial track pitch (0x18EC), bank_dur_ms (0x18F0), cur_flags (0x18F4), eof_drain_banks (0x18F8):
        first_pitch = track_table.first?.try(&.pitch_reg) || 0x02AB_u16
        first_pitch = 0x02AB_u16 if first_pitch == 0_u16
        first_flags = track_table.first?.try(&.flags) || 0x0001_u16
        IO::ByteFormat::LittleEndian.encode(first_pitch.to_u32, base_elf[text_off + 0x18EC, 4])
        initial_bank_dur = 2446677_u32 // first_pitch.to_u32
        initial_bank_dur >>= 1 if (first_flags & 0x0002_u16) != 0_u16
        IO::ByteFormat::LittleEndian.encode(initial_bank_dur, base_elf[text_off + 0x18F0, 4])
        IO::ByteFormat::LittleEndian.encode(first_flags.to_u32, base_elf[text_off + 0x18F4, 4])
        IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[text_off + 0x18F8, 4])

        # Store legacy 8-byte static track table at 0x1920..0x1987 (at most 13 static slots for ABI/spec compatibility):
        static_track_count.times do |i|
          tinfo = track_table[i]
          entry_pos = text_off + 0x1920 + i.to_u32 * 8
          IO::ByteFormat::LittleEndian.encode(tinfo.lba, base_elf[entry_pos, 4])
          IO::ByteFormat::LittleEndian.encode(tinfo.bank_count.clamp(0_u32, 0xFFFF_u32).to_u16, base_elf[entry_pos + 4, 2])
          IO::ByteFormat::LittleEndian.encode(tinfo.pitch_reg, base_elf[entry_pos + 6, 2])
        end

        # Store expanded 16-byte track table at 0x5B20..0x5C1F (up to 15 static slots + slot 15 at 0x5C10 for dynamic LBA streams;
        # leaves 0x5C20..0x5FFF = 992 bytes free for position-independent helper subroutines below 0x6000 wavBuffer!):
        # Layout per 16-byte slot: +0: lba (u32), +4: bank_count (u32), +8: pitch_reg (u16), +10: flags (u16), +12: reserved (u32)
        ext_static_count = Math.min(track_table.size, 15)
        IO::ByteFormat::LittleEndian.encode(ext_static_count.to_u32, base_elf[text_off + 0x5B10, 4]) if ext_static_count > 0
        ext_static_count.times do |i|
          tinfo = track_table[i]
          epos = text_off + 0x5B20 + i.to_u32 * 16
          IO::ByteFormat::LittleEndian.encode(tinfo.lba, base_elf[epos, 4])
          IO::ByteFormat::LittleEndian.encode(tinfo.bank_count, base_elf[epos + 4, 4])
          IO::ByteFormat::LittleEndian.encode(tinfo.pitch_reg, base_elf[epos + 8, 2])
          IO::ByteFormat::LittleEndian.encode(tinfo.flags, base_elf[epos + 10, 2])
          IO::ByteFormat::LittleEndian.encode(0_u32, base_elf[epos + 12, 4])
        end

        # Store debug format strings in .data (zero code size cost):
        ref_msg = ">>> Stream bank %d to 0x%x\n\0"
        ref_msg.to_slice.copy_to(base_elf[text_off + 0x1990, ref_msg.bytesize])

        play_msg = ">>> Play track %d\n\0"
        play_msg.to_slice.copy_to(base_elf[text_off + 0x19B0, play_msg.bytesize])

        seek_msg = ">>> Seek bank %d\n\0"
        seek_msg.to_slice.copy_to(base_elf[text_off + 0x19C8, seek_msg.bytesize])

        if audio_data
          # Patch PlaySound: point wavBuffer to 0x6000
          base_elf[text_off + 0x194, 4].copy_from(Bytes[0x00, 0x60, 0x42, 0x24]) # addiu v0, v0, 0x6000

          # Patch 32-bit transfer size:
          hi_size = (total_chunk_size >> 16).to_u16
          lo_size = (total_chunk_size & 0xFFFF).to_u16

          lui_at = (0x0F_u32 << 26) | (1_u32 << 16) | hi_size.to_u32
          ori_at = (0x0D_u32 << 26) | (1_u32 << 21) | (1_u32 << 16) | lo_size.to_u32
          sw_at = (0x2B_u32 << 26) | (29_u32 << 21) | (1_u32 << 16) | 0x10_u32

          IO::ByteFormat::LittleEndian.encode(lui_at, base_elf[text_off + 0x268, 4])
          base_elf[text_off + 0x26c, 4].copy_from(Bytes[0x40, 0x00, 0x62, 0x24]) # addiu v0, v1, 0x40
          IO::ByteFormat::LittleEndian.encode(ori_at, base_elf[text_off + 0x270, 4])
          IO::ByteFormat::LittleEndian.encode(sw_at, base_elf[text_off + 0x274, 4])

          # Patch voice volumes in PlaySound at 0x20c and 0x22c to 0x2000 (comfortable level)
          base_elf[text_off + 0x20c, 4].copy_from(Bytes[0x00, 0x20, 0x05, 0x24])
          base_elf[text_off + 0x22c, 4].copy_from(Bytes[0x00, 0x20, 0x05, 0x24])

          # Patch pitch at .text+0x434: li a1, base_pitch (dynamic sample rate pitch on 48.0 kHz SPU2 core)
          base_elf[text_off + 0x434, 4].copy_from(Bytes[
            (base_pitch & 0xFF).to_u8,
            ((base_pitch >> 8) & 0xFF).to_u8,
            0x05_u8,
            0x24_u8,
          ])
        else
          # Silence original PlaySound (0x170): jr $ra, nop
          base_elf[text_off + 0x170, 4].copy_from(Bytes[0x08, 0x00, 0xE0, 0x03])
          base_elf[text_off + 0x174, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])
        end

        # Emit auxiliary streaming subroutines in 0x5C20..0x5FFF (992-byte region inside PT_LOAD 0x0000..0x6000)
        # so main streaming loop & command dispatcher fit well under the 1,780-byte 0x04dc..0x0bd0 budget!
        sub_mips = MipsEmitter.new(0x00005c20_u32)

        # ================= HELPER: spu_dma_helper(A2 = iop_src, A3 = spu_dst, S4 = byte_len) =================
        sub_mips.label("spu_dma_helper")
        sub_mips.addiu(SP, SP, -32)
        sub_mips.sw(RA, 28, SP)
        sub_mips.sw(A2, 24, SP)
        sub_mips.sw(A3, 20, SP)
        sub_mips.ori(S6, ZERO, 64)
        sub_mips.label("sirx_vt_retry")
        sub_mips.sw(S4, 16, SP)
        sub_mips.lw(A2, 24, SP)
        sub_mips.lw(A3, 20, SP)
        sub_mips.move(A1, ZERO)
        sub_mips.addiu(T9, S0, 0x0f34) # sceSdVoiceTrans
        sub_mips.jalr(T9); sub_mips.move(A0, ZERO)
        sub_mips.bgez(V0, "sirx_vt_ok")
        sub_mips.addiu(S6, S6, -1)
        sub_mips.blez(S6, "sirx_vt_ok")
        sub_mips.nop
        sub_mips.jalr(FP); sub_mips.ori(A0, ZERO, 500)
        sub_mips.beq(ZERO, ZERO, "sirx_vt_retry")
        sub_mips.nop
        sub_mips.label("sirx_vt_ok")
        sub_mips.ori(A1, ZERO, 1)      # SD_TRANS_STATUS_WAIT
        sub_mips.addiu(T9, S0, 0x0f3c) # sceSdVoiceTransStatus
        sub_mips.jalr(T9); sub_mips.move(A0, ZERO)
        sub_mips.ori(S6, ZERO, 64)
        sub_mips.label("sirx_post_wait")
        sub_mips.move(A1, ZERO) # SD_TRANS_STATUS_CHECK (0): confirm DMA idle before staging_buf reuse!
        sub_mips.addiu(T9, S0, 0x0f3c)
        sub_mips.jalr(T9); sub_mips.move(A0, ZERO)
        sub_mips.bgtz(V0, "sirx_post_drain")
        sub_mips.addiu(S6, S6, -1)
        sub_mips.blez(S6, "sirx_post_drain")
        sub_mips.nop
        sub_mips.jalr(FP); sub_mips.ori(A0, ZERO, 500)
        sub_mips.beq(ZERO, ZERO, "sirx_post_wait")
        sub_mips.nop
        sub_mips.label("sirx_post_drain")
        sub_mips.jalr(FP); sub_mips.ori(A0, ZERO, 5000) # 5.0 ms full 16 KB SPU2 Core 0 FIFO drain!
        sub_mips.lw(RA, 28, SP)
        sub_mips.nop
        sub_mips.jr(RA); sub_mips.addiu(SP, SP, 32)

        # ================= HELPER: read_and_dma_bank(A0 = bank_slot 0 or 1) =================
        sub_mips.label("read_and_dma_bank")
        sub_mips.addiu(SP, SP, -64)
        sub_mips.sw(RA, 60, SP)
        sub_mips.sw(S6, 44, SP)
        sub_mips.move(S1, A0) # bank_slot: 0 = Bank A, 1 = Bank B

        # If eof_drain_banks != 0, fill staging_buf with clean ADPCM silence instead of reading disc:
        sub_mips.lw(T0, 0x18F8, S0)
        sub_mips.lw(T1, 0x1900, S0) # cur_track (fills T0 load-delay slot)
        sub_mips.beqz(T0, "rad_read_disc")
        sub_mips.addiu(T0, T0, 1)
        sub_mips.sw(T0, 0x18F8, S0) # eof_drain_banks -> 2
        sub_mips.addiu(T4, S0, 0x1A00)
        sub_mips.ori(T5, ZERO, 1024)
        sub_mips.ori(T7, ZERO, 0x020C) # byte 0 = 0x0C (silent shift), byte 1 = 0x02 (repeat)
        sub_mips.label("eof_zero_loop")
        sub_mips.sw(T7, 0, T4)
        sub_mips.sw(ZERO, 4, T4)
        sub_mips.sw(ZERO, 8, T4)
        sub_mips.sw(ZERO, 12, T4)
        sub_mips.addiu(T5, T5, -1)
        sub_mips.bgtz(T5, "eof_zero_loop")
        sub_mips.addiu(T4, T4, 16)
        sub_mips.beq(ZERO, ZERO, "patch_bank_flags")
        sub_mips.addiu(T6, S0, 0x1A00)

        sub_mips.label("rad_read_disc")
        sub_mips.sll(T2, T1, 4) # cur_track * 16
        sub_mips.addiu(T3, S0, 0x5B20)
        sub_mips.addu(T3, T3, T2)
        sub_mips.lw(S4, 0, T3) # start_lba (32-bit)
        sub_mips.lw(S5, 4, T3) # bank_count (32-bit)

        sub_mips.lw(T4, 0x1904, S0) # cur_bank_idx
        sub_mips.ori(S6, ZERO, 32)  # retry counter (fills T4 load-delay slot)
        sub_mips.sltu(T5, T4, S5)
        sub_mips.bnez(T5, "bank_in_range")
        sub_mips.addiu(T9, S0, 0x0bec) # sceCdSync
        sub_mips.move(T4, ZERO)
        sub_mips.label("bank_in_range")

        sub_mips.sll(T5, T4, 3)   # cur_bank_idx * 8 sectors
        sub_mips.addu(S4, S4, T5) # S4 = target LBA

        sub_mips.label("sirx_cd_retry")
        sub_mips.jalr(T9); sub_mips.ori(A0, ZERO, 1)
        sub_mips.bnez(V0, "sirx_cd_busy")
        sub_mips.move(A0, S4)
        sub_mips.ori(A1, ZERO, 8)
        sub_mips.addiu(A2, S0, 0x1A00)
        sub_mips.addiu(T9, S0, 0x0be4) # sceCdRead
        sub_mips.jalr(T9); sub_mips.addiu(A3, S0, 0x0c04)
        sub_mips.bnez(V0, "sirx_cd_ok")
        sub_mips.label("sirx_cd_busy")
        sub_mips.addiu(S6, S6, -1)
        sub_mips.blez(S6, "sirx_cd_ok")
        sub_mips.ori(A0, ZERO, 2000)
        sub_mips.jalr(FP); sub_mips.nop
        sub_mips.beq(ZERO, ZERO, "sirx_cd_retry")
        sub_mips.addiu(T9, S0, 0x0bec)

        sub_mips.label("sirx_cd_ok")
        sub_mips.addiu(T9, S0, 0x0bec) # sceCdSync(0)
        sub_mips.jalr(T9); sub_mips.move(A0, ZERO)

        sub_mips.addiu(T6, S0, 0x1A00)
        sub_mips.move(T4, T6)
        sub_mips.ori(T5, ZERO, 1024)
        sub_mips.ori(T7, ZERO, 0x02)
        sub_mips.label("scrub_adpcm_flags")
        sub_mips.sb(T7, 1, T4)
        sub_mips.addiu(T5, T5, -1)
        sub_mips.bgtz(T5, "scrub_adpcm_flags")
        sub_mips.addiu(T4, T4, 16)

        # Unified Mono (16 KB -> 0x15000 / 0x19000) & Stereo (2 x 8 KB -> 0x15000+0x19000 / 0x17000+0x1B000) DMA:
        sub_mips.label("patch_bank_flags")
        sub_mips.lw(S2, 0x18F4, S0)    # cur_flags
        sub_mips.ori(S4, ZERO, 0x4000) # default mono DMA size = 16 KB
        sub_mips.andi(S2, S2, 2)       # stereo bit
        sub_mips.beqz(S2, "rad_sz_ok")
        sub_mips.lui(S3, 0x0001)
        sub_mips.ori(S4, ZERO, 0x2000) # stereo per-channel DMA size = 8 KB
        sub_mips.label("rad_sz_ok")
        sub_mips.ori(S3, S3, 0x5000) # 0x15000
        sub_mips.bnez(S1, "rad_flag_b")
        sub_mips.ori(T7, ZERO, 0x06)
        sub_mips.sb(T7, 1, T6)
        sub_mips.beqz(S2, "rad_do_dma")
        sub_mips.nop
        sub_mips.beq(ZERO, ZERO, "rad_do_dma")
        sub_mips.sb(T7, 0x2001, T6)

        sub_mips.label("rad_flag_b")
        sub_mips.addu(S3, S3, S4) # 0x19000 (mono) or 0x17000 (stereo Left B)
        sub_mips.ori(T7, ZERO, 0x03)
        sub_mips.sb(T7, 0x3FF1, T6)
        sub_mips.beqz(S2, "rad_do_dma")
        sub_mips.nop
        sub_mips.sb(T7, 0x1FF1, T6)

        sub_mips.label("rad_do_dma")
        sub_mips.addiu(T9, S0, 0x0fc0) # FlushDcache
        sub_mips.jalr(T9); sub_mips.sw(ZERO, 0x1918, S0)
        sub_mips.addiu(A2, S0, 0x1A00)
        sub_mips.bal("spu_dma_helper")
        sub_mips.move(A3, S3)
        sub_mips.beqz(S2, "rad_post_dma")
        sub_mips.addiu(A2, S0, 0x3A00)
        sub_mips.bal("spu_dma_helper")
        sub_mips.addiu(A3, S3, 0x4000)

        sub_mips.label("rad_post_dma")
        sub_mips.lw(T0, 0x18F8, S0)
        sub_mips.lw(A1, 0x1904, S0)
        sub_mips.bnez(T0, "rad_epilogue")
        sub_mips.addiu(A0, S0, 0x1990)

        sub_mips.sltiu(T1, A1, 6)
        sub_mips.beqz(T1, "skip_refill_print")
        sub_mips.addiu(T9, S0, 0x1030) # printf
        sub_mips.jalr(T9); sub_mips.move(A2, S3)
        sub_mips.label("skip_refill_print")

        sub_mips.lw(T4, 0x1904, S0)
        sub_mips.lw(T0, 0x18F4, S0) # cur_flags
        sub_mips.addiu(T4, T4, 1)
        sub_mips.sltu(T5, T4, S5)
        sub_mips.bnez(T5, "store_bank_advance")
        sub_mips.andi(T0, T0, 1)
        sub_mips.bnez(T0, "wrap_loop_bank")
        sub_mips.ori(T1, ZERO, 1)
        sub_mips.beq(ZERO, ZERO, "store_bank_advance")
        sub_mips.sw(T1, 0x18F8, S0)
        sub_mips.label("wrap_loop_bank")
        sub_mips.move(T4, ZERO)
        sub_mips.label("store_bank_advance")
        sub_mips.sw(T4, 0x1904, S0)

        sub_mips.label("rad_epilogue")
        sub_mips.addiu(S2, S0, 0x0f0c) # sceSdSetParam
        sub_mips.addiu(S3, S0, 0x0f14) # sceSdSetSwitch
        sub_mips.lw(S6, 44, SP)
        sub_mips.lw(RA, 60, SP)
        sub_mips.addiu(S4, S0, 0x0f1c) # sceSdSetAddr
        sub_mips.jr(RA); sub_mips.addiu(SP, SP, 64)

        # ================= HELPER: mute_voice0_sub, koff_voice0_sub & set_all_volumes =================
        sub_mips.label("mute_voice0_sub")
        sub_mips.addiu(SP, SP, -16)
        sub_mips.sw(RA, 12, SP)
        [0x0200, 0x0000, 0x0100, 0x0202, 0x0002, 0x0102].each do |vreg|
          sub_mips.ori(A0, ZERO, vreg)
          sub_mips.jalr(S2); sub_mips.move(A1, ZERO)
        end
        sub_mips.lw(RA, 12, SP)
        sub_mips.nop
        sub_mips.jr(RA); sub_mips.addiu(SP, SP, 16)

        sub_mips.label("koff_voice0_sub")
        sub_mips.addiu(SP, SP, -16)
        sub_mips.sw(RA, 12, SP)
        sub_mips.bal("mute_voice0_sub")
        sub_mips.nop
        sub_mips.ori(A0, ZERO, 0x0400)
        sub_mips.jalr(S2); sub_mips.move(A1, ZERO)
        sub_mips.ori(A0, ZERO, 0x0402)
        sub_mips.jalr(S2); sub_mips.move(A1, ZERO)
        sub_mips.ori(A0, ZERO, 0x1600)
        sub_mips.jalr(S3); sub_mips.ori(A1, ZERO, 3)
        sub_mips.jalr(FP); sub_mips.ori(A0, ZERO, 100)
        sub_mips.ori(A0, ZERO, 0x1600)
        sub_mips.jalr(S3); sub_mips.move(A1, ZERO)
        sub_mips.lw(RA, 12, SP)
        sub_mips.nop
        sub_mips.jr(RA); sub_mips.addiu(SP, SP, 16)

        sub_mips.label("set_all_volumes")
        sub_mips.addiu(SP, SP, -16)
        sub_mips.sw(RA, 12, SP)
        sub_mips.addiu(S1, S0, 0x18E0)
        sub_mips.ori(S7, ZERO, 6)
        sub_mips.label("sav_m_loop")
        sub_mips.lhu(A0, 0, S1)
        sub_mips.addiu(S7, S7, -1)
        sub_mips.jalr(S2); sub_mips.ori(A1, ZERO, 0x3FFF)
        sub_mips.bgtz(S7, "sav_m_loop")
        sub_mips.addiu(S1, S1, 2)

        sub_mips.lw(S1, 0x1910, S0)
        sub_mips.lw(S7, 0x18F4, S0)
        sub_mips.move(A0, ZERO)
        sub_mips.jalr(S2); sub_mips.move(A1, S1)
        sub_mips.ori(A0, ZERO, 0x0002)
        sub_mips.jalr(S2); sub_mips.move(A1, ZERO)
        sub_mips.andi(S7, S7, 2)
        sub_mips.bnez(S7, "sav_stereo_pan")
        sub_mips.move(A1, S1)
        sub_mips.jalr(S2); sub_mips.ori(A0, ZERO, 0x0100)
        sub_mips.move(A1, ZERO)
        sub_mips.beq(ZERO, ZERO, "sav_done")
        sub_mips.ori(A0, ZERO, 0x0102)
        sub_mips.label("sav_stereo_pan")
        sub_mips.move(A1, ZERO)
        sub_mips.jalr(S2); sub_mips.ori(A0, ZERO, 0x0100)
        sub_mips.move(A1, S1)
        sub_mips.ori(A0, ZERO, 0x0102)
        sub_mips.label("sav_done")
        sub_mips.jalr(S2); sub_mips.nop
        sub_mips.lw(RA, 12, SP)
        sub_mips.nop
        sub_mips.jr(RA)
        sub_mips.addiu(SP, SP, 16)

        sub_mips.resolve!
        sub_bytes = sub_mips.to_slice
        if sub_bytes.size > (0x6000 - 0x5c20)
          raise "Streaming helper code too large: #{sub_bytes.size} bytes > #{0x6000 - 0x5c20} bytes max"
        end
        base_elf[text_off + 0x5c20, sub_bytes.size].copy_from(sub_bytes)

        # Emit Streaming Engine MIPS code at 0x4dc (never returns), importing helper labels from `sub_mips`:
        mips = MipsEmitter.new(0x000004dc_u32)
        sub_mips.labels.each { |lname, lvaddr| mips.labels[lname] = lvaddr }
        mips.label("entry")
        mips.addiu(SP, SP, -32)

        # Module base in S0
        mips.bal("get_base")
        mips.nop
        mips.label("get_base")
        mips.addiu(S0, RA, -mips.labels["get_base"].to_i32)

        # Direct SPU2 Hardware Initialization (only if no startup audio was initialized)
        unless audio_data
          mips.addiu(T9, S0, 0x0f04) # sceSdInit
          mips.jalr(T9); mips.move(A0, ZERO)
        end

        # SPU2 Interrupt Setup: CpuEnableIntr (0x0f8c), EnableIntr (0x0f84)
        mips.addiu(T9, S0, 0x0f8c) # CpuEnableIntr
        mips.jalr(T9); mips.addiu(S1, S0, 0x0f84)
        mips.jalr(S1); mips.ori(A0, ZERO, 0x24) # DMA channel 4 (SPU2 Core 0)
        mips.jalr(S1); mips.ori(A0, ZERO, 0x28) # DMA channel 7 (SPU2 Core 1)
        mips.jalr(S1); mips.ori(A0, ZERO, 9)    # SPU2 Interrupt

        # Initialize callee-saved function pointers (FP = DelayThread stub at 0x10b4!)
        mips.addiu(S2, S0, 0x0f0c) # sceSdSetParam
        mips.addiu(S3, S0, 0x0f14) # sceSdSetSwitch
        mips.addiu(S4, S0, 0x0f1c) # sceSdSetAddr

        # Open Core 0/1 Master Volume, Core 1 Broadcast, and initial Voice 0 stereo volume:
        mips.bal("set_all_volumes")
        mips.addiu(FP, S0, 0x10b4) # DelayThread

        # ================= MAIN STREAMING LOOP =================
        mips.label("stream_loop")
        # DelayThread(10000) -> sleep 10 ms (finer polling & responsive controls)
        mips.jalr(FP)
        mips.ori(A0, ZERO, 10000)

        # ================= PROCESS COMMAND FIFO =================
        mips.label("process_cmd_loop")
        # Check FIFO: head at 0x5a00, tail at 0x5a04
        mips.lw(T2, 0x5a00, S0)
        mips.label("process_cmd_loop_next")
        mips.lw(T3, 0x5a04, S0)
        mips.beq(T2, T3, "chk_streaming")
        mips.sll(T4, T3, 2)

        # Pop: T0 = buffer[tail]
        mips.addiu(T4, T4, 0x5a10)
        mips.addu(T4, S0, T4)
        mips.lw(T0, 0, T4)

        # Advance tail: tail = (tail + 1) & 63
        mips.addiu(T3, T3, 1)
        mips.andi(T3, T3, 63)
        mips.sw(T3, 0x5a04, S0)

        # Rapid Track-Swap / Seek Coalescing:
        # Classify T0 into T5 = 1 (Play Track 0x01XX / Dynamic Play 0x7XXXXXXX) or T5 = 2 (Seek 0x0002XXXX / 0x9XXXXXXX):
        mips.srl(T8, T0, 8)
        mips.ori(T5, ZERO, 1)
        mips.beq(T8, T5, "coal_scan_init")
        mips.srl(T8, T0, 28)
        mips.ori(T4, ZERO, 7)
        mips.beq(T8, T4, "coal_scan_init")
        mips.ori(T5, ZERO, 2)
        mips.ori(T4, ZERO, 9)
        mips.beq(T8, T4, "coal_scan_init")
        mips.srl(T8, T0, 16)
        mips.bne(T8, T5, "dispatch_cmd")
        mips.nop

        mips.label("coal_scan_init")
        mips.move(T6, T3) # scan_idx = new_tail
        mips.label("coal_scan_loop")
        mips.beq(T6, T2, "dispatch_cmd")
        mips.sll(T7, T6, 2)
        mips.addiu(T7, T7, 0x5a10)
        mips.addu(T7, S0, T7)
        mips.lw(T7, 0, T7)
        mips.addiu(T6, T6, 1) # fills T7 load-delay slot!
        mips.beqz(T7, "process_cmd_loop_next")
        mips.lw(T2, 0x5a00, S0)
        mips.srl(T8, T7, 8)
        mips.ori(T4, ZERO, 1)
        mips.beq(T8, T4, "process_cmd_loop_next")
        mips.srl(T8, T7, 28)
        mips.ori(T4, ZERO, 7)
        mips.beq(T8, T4, "process_cmd_loop_next")
        mips.ori(T4, ZERO, 2)
        mips.bne(T5, T4, "coal_scan_next")
        mips.ori(T9, ZERO, 9)
        mips.beq(T8, T9, "process_cmd_loop_next")
        mips.srl(T8, T7, 16)
        mips.beq(T8, T4, "process_cmd_loop_next")
        mips.nop
        mips.label("coal_scan_next")
        mips.beq(ZERO, ZERO, "coal_scan_loop")
        mips.andi(T6, T6, 63)

        # Dispatch command in T0:
        mips.label("dispatch_cmd")

        # Case 0: Stop (hold SD_S_KOFF >= 100 us on Voices 0+1 so SPU2 48 kHz tick latches key-off cleanly)
        mips.bnez(T0, "chk_cmd_pause")
        mips.ori(T2, ZERO, 2)
        mips.bal("koff_voice0_sub")
        mips.sw(ZERO, 0x1904, S0) # cur_bank_idx = 0
        mips.sw(ZERO, 0x1908, S0) # next_refill_bank = 0
        mips.sw(ZERO, 0x1918, S0) # timer_accum_ms = 0
        mips.sw(ZERO, 0x18F8, S0) # eof_drain_banks = 0
        mips.beq(ZERO, ZERO, "process_cmd_loop")
        mips.sw(ZERO, 0x190c, S0) # play_state = 0 (stopped)

        mips.label("chk_cmd_pause")
        mips.bne(T0, T2, "chk_cmd_resume")
        mips.ori(T3, ZERO, 3)
        mips.lw(T4, 0x190c, S0)
        mips.ori(T5, ZERO, 1)
        mips.bne(T4, T5, "process_cmd_loop_next")
        mips.lw(T2, 0x5a00, S0)
        mips.ori(T5, ZERO, 2)
        mips.bal("mute_voice0_sub")
        mips.sw(T5, 0x190c, S0) # play_state = 2 (paused)
        mips.beq(ZERO, ZERO, "process_cmd_loop_next"); mips.lw(T2, 0x5a00, S0)

        mips.label("chk_cmd_resume")
        mips.bne(T0, T3, "chk_cmd_play")
        mips.ori(T2, ZERO, 1)
        mips.lw(T4, 0x190c, S0)
        mips.ori(T5, ZERO, 2)
        mips.bne(T4, T5, "process_cmd_loop_next")
        mips.lw(T2, 0x5a00, S0)
        mips.label("do_resume")
        mips.bal("set_all_volumes")
        mips.nop
        mips.lw(A1, 0x18EC, S0) # restore cur_pitch on Voice 0 & Voice 1
        mips.nop
        mips.jalr(S2); mips.ori(A0, ZERO, 0x0200)
        mips.lw(A1, 0x18EC, S0)
        mips.nop
        mips.jalr(S2); mips.ori(A0, ZERO, 0x0202)
        mips.ori(T2, ZERO, 1)
        mips.beq(ZERO, ZERO, "process_cmd_loop")
        mips.sw(T2, 0x190c, S0) # play_state = 1

        mips.label("chk_cmd_play")
        mips.bne(T0, T2, "chk_cmd_seek")
        mips.srl(T2, T0, 16)
        mips.lw(T2, 0x190c, S0)
        mips.ori(T3, ZERO, 2)
        mips.beq(T2, T3, "do_resume") # If paused, resume
        mips.move(A0, ZERO)
        mips.bal("start_track")
        mips.nop
        mips.beq(ZERO, ZERO, "process_cmd_loop_next"); mips.lw(T2, 0x5a00, S0)

        mips.label("chk_cmd_seek")
        # Check if (cmd >> 16) == 2 (Legacy 16-bit Seek to Bank N)
        mips.ori(T3, ZERO, 2)
        mips.bne(T2, T3, "chk_cmd_seek28")
        mips.srl(T2, T0, 28)
        mips.bal("seek_stream_bank")
        mips.andi(A1, T0, 0xFFFF)
        mips.beq(ZERO, ZERO, "process_cmd_loop_next"); mips.lw(T2, 0x5a00, S0)

        mips.label("chk_cmd_seek28")
        # Check if (cmd >> 28) == 9 (28-bit Seek to Bank N for 6-hour+ / high-rate streams)
        mips.ori(T3, ZERO, 9)
        mips.bne(T2, T3, "chk_cmd_cdvd_seek")
        mips.srl(T2, T0, 24)
        mips.sll(A1, T0, 4)
        mips.bal("seek_stream_bank")
        mips.srl(A1, A1, 4)
        mips.beq(ZERO, ZERO, "process_cmd_loop_next"); mips.lw(T2, 0x5a00, S0)

        mips.label("chk_cmd_cdvd_seek")
        # Check if (cmd >> 24) == 0x53 ('S' = CDVD seek probe for hardware entropy)
        mips.ori(T3, ZERO, 0x53)
        mips.bne(T2, T3, "chk_cmd_track")
        mips.srl(T2, T0, 8)
        mips.sll(A0, T0, 8)
        mips.addiu(T9, S0, 0x0bf4) # sceCdSeek (stub at 0x0bf4)
        mips.jalr(T9); mips.srl(A0, A0, 8)
        mips.addiu(T9, S0, 0x0bec) # sceCdSync(0)
        mips.jalr(T9); mips.move(A0, ZERO)
        mips.beq(ZERO, ZERO, "process_cmd_loop_next"); mips.lw(T2, 0x5a00, S0)

        mips.label("chk_cmd_track")
        # Check if (cmd >> 8) == 1 (Play Static Track N)
        mips.ori(T3, ZERO, 1)
        mips.bne(T2, T3, "chk_cmd_vol")
        mips.ori(T3, ZERO, 0x10)
        mips.bal("start_track")
        mips.andi(A0, T0, 0xFF)
        mips.beq(ZERO, ZERO, "process_cmd_loop_next"); mips.lw(T2, 0x5a00, S0)

        mips.label("chk_cmd_vol")
        # Check if (cmd >> 8) == 0x10 (Volume)
        mips.bne(T2, T3, "chk_cmd_dyn_lba")
        mips.andi(T4, T0, 0xFF)
        mips.sll(T4, T4, 6) # vol << 6
        mips.lw(T5, 0x190c, S0)
        mips.sw(T4, 0x1910, S0) # fills T5 load-delay slot
        mips.ori(T6, ZERO, 2)
        mips.beq(T5, T6, "process_cmd_loop_next") # keep muted if currently paused
        mips.lw(T2, 0x5a00, S0)
        mips.bal("set_all_volumes")
        mips.nop
        mips.beq(ZERO, ZERO, "process_cmd_loop_next"); mips.lw(T2, 0x5a00, S0)

        # Dynamic Path/PAK Stream Slot 15 at 0x5C10..0x5C1F:
        #   0x6XXXXXXX -> 28-bit start_lba
        #   0x8XXXXXXX -> 28-bit bank_count
        #   0x7XXXXXXX -> (flags << 14) | pitch_reg (or legacy (pitch_reg << 14) | bank_count_14)
        mips.label("chk_cmd_dyn_lba")
        mips.srl(T2, T0, 28)
        mips.ori(T3, ZERO, 6)
        mips.bne(T2, T3, "chk_cmd_dyn_banks")
        mips.sll(T4, T0, 4)
        mips.srl(T4, T4, 4)
        mips.sw(ZERO, 0x191C, S0) # clear pending_dyn_banks
        mips.beq(ZERO, ZERO, "process_cmd_loop")
        mips.sw(T4, 0x5C10, S0) # ext_track_table[15].lba

        mips.label("chk_cmd_dyn_banks")
        mips.ori(T3, ZERO, 8)
        mips.bne(T2, T3, "chk_cmd_dyn_play")
        mips.srl(T4, T4, 4)
        mips.sw(T4, 0x5C14, S0) # ext_track_table[15].bank_count (28-bit!)
        mips.beq(ZERO, ZERO, "process_cmd_loop")
        mips.sw(T4, 0x191C, S0) # mark pending_dyn_banks != 0

        mips.label("chk_cmd_dyn_play")
        mips.ori(T3, ZERO, 7)
        mips.bne(T2, T3, "process_cmd_loop")
        mips.lw(T6, 0x191C, S0)
        mips.andi(T4, T0, 0x3FFF) # fills T6 load-delay slot
        mips.beqz(T6, "dyn_play_legacy")
        mips.srl(T5, T0, 14)
        # New 28-bit protocol: 0x5C14 already holds 28-bit bank_count; T4 = pitch_reg, (T5 & 0x3FFF) = flags
        mips.andi(T5, T5, 0x3FFF)
        mips.sh(T4, 0x5C18, S0) # pitch_reg
        mips.sh(T5, 0x5C1A, S0) # flags (bit 0 = loop, bit 1 = stereo)
        mips.beq(ZERO, ZERO, "dyn_play_launch")
        mips.sw(ZERO, 0x191C, S0)

        mips.label("dyn_play_legacy")
        mips.andi(T5, T5, 0x3FFF)
        mips.sw(T4, 0x5C14, S0) # legacy 14-bit bank_count
        mips.sh(T5, 0x5C18, S0) # pitch_reg
        mips.ori(T6, ZERO, 1)
        mips.sh(T6, 0x5C1A, S0) # flags = 1 (looping mono)

        mips.label("dyn_play_launch")
        mips.bal("start_track_raw")
        mips.ori(A0, ZERO, 15)
        mips.beq(ZERO, ZERO, "process_cmd_loop_next"); mips.lw(T2, 0x5a00, S0)

        # ================= CHECK STREAMING REFILL =================
        mips.label("chk_streaming")
        mips.lw(T0, 0x190c, S0)
        mips.ori(T1, ZERO, 1)
        mips.bne(T0, T1, "stream_loop")
        mips.ori(A0, ZERO, 0x2240) # Core 0 Voice 0 SD_VA_NAX

        # Poll live SPU2 Core 0 Voice 0 hardware NAX (sceSdGetAddr(0x2240) at 0x0F24)
        mips.addiu(T9, S0, 0x0f24)
        mips.jalr(T9); mips.nop
        mips.srl(T0, V0, 8) # 256B page
        mips.addiu(T1, T0, -0x0150)
        mips.sltiu(T2, T1, 0x0080)
        mips.beqz(T2, "stream_timer_fallback")
        mips.lw(T3, 0x1908, S0) # next_refill_bank (0 = Bank A, 1 = Bank B)

        mips.lw(T4, 0x18F4, S0)    # cur_flags
        mips.ori(T5, ZERO, 0x003E) # default mono safe page span (62 pages)
        mips.andi(T4, T4, 2)       # stereo bit
        mips.beqz(T4, "nax_mono_bounds")
        mips.ori(T6, ZERO, 0x0151) # Bank A safe start page (both mono & stereo!)
        # Stereo: Voice 0 plays Left ping-pong [0x15000..0x16FFF] (Bank A) and [0x17000..0x18FFF] (Bank B)
        mips.ori(T5, ZERO, 0x001E) # stereo safe page span (30 pages)
        mips.bnez(T3, "nax_check_window")
        mips.nop
        mips.beq(ZERO, ZERO, "nax_check_window")
        mips.ori(T6, ZERO, 0x0171) # Left Bank B safe start page

        mips.label("nax_mono_bounds")
        mips.bnez(T3, "nax_check_window")
        mips.nop
        mips.ori(T6, ZERO, 0x0191) # Mono Bank B safe start page

        mips.label("nax_check_window")
        mips.subu(T1, T0, T6)
        mips.sltu(T2, T1, T5)
        mips.beqz(T2, "stream_loop")
        mips.nop

        mips.label("do_stream_refill")
        # Check if non-looping stream finished draining its final audio bank into the silence bank:
        mips.lw(T7, 0x18F8, S0)
        mips.nop
        mips.sltiu(T8, T7, 2)
        mips.bnez(T8, "refill_next_bank")
        mips.move(A0, T3)
        # Final real bank finished playing; Voice 0/1 just entered the silence bank -> stop cleanly!
        mips.bal("koff_voice0_sub")
        mips.sw(ZERO, 0x18F8, S0)
        mips.beq(ZERO, ZERO, "stream_loop")
        mips.sw(ZERO, 0x190c, S0)

        mips.label("refill_next_bank")
        mips.bal("read_and_dma_bank")
        mips.nop
        mips.lw(T3, 0x1908, S0)
        mips.nop
        mips.xori(T1, T3, 1)
        mips.beq(ZERO, ZERO, "stream_loop")
        mips.sw(T1, 0x1908, S0)

        # Fallback elapsed timer (+10 ms per loop tick) only when sceSdGetAddr returns 0:
        mips.label("stream_timer_fallback")
        mips.lw(T0, 0x1918, S0) # timer_accum_ms
        mips.lw(T1, 0x18F0, S0) # bank_dur_ms
        mips.addiu(T0, T0, 10)  # +10 ms
        mips.sw(T0, 0x1918, S0)
        mips.sltu(T2, T0, T1)
        mips.bnez(T2, "stream_loop")
        mips.lw(T3, 0x1908, S0)
        mips.beq(ZERO, ZERO, "do_stream_refill")
        mips.nop

        mips.label("print_s6_msg")
        mips.addiu(T9, S0, 0x1030) # printf
        mips.jr(T9)
        mips.move(A1, S6)

        # ================= HELPER: start_track & start_track_raw =================
        mips.label("start_track")
        mips.lw(T0, 0x1914, S0) # total_tracks
        mips.nop
        mips.sltu(T1, A0, T0)
        mips.bnez(T1, "start_track_raw")
        mips.nop
        mips.move(A0, ZERO)

        mips.label("start_track_raw")
        mips.addiu(SP, SP, -64)
        mips.sw(RA, 60, SP)
        mips.sw(S6, 24, SP)
        mips.move(S6, A0)

        # Print ">>> Play track %d\n"
        mips.bal("print_s6_msg")
        mips.addiu(A0, S0, 0x19B0)

        # Set cur_track = S6 & load pitch_reg + flags from expanded 16B table at 0x5B20:
        mips.sw(S6, 0x1900, S0)
        mips.sll(T2, S6, 4) # S6 * 16
        mips.addiu(T3, S0, 0x5B20)
        mips.addu(T3, T3, T2)
        mips.lhu(A1, 8, T3)       # pitch_reg
        mips.lhu(T4, 10, T3)      # flags
        mips.sw(ZERO, 0x1904, S0) # cur_bank_idx = 0 (fills T4 load-delay slot)
        mips.sw(T4, 0x18F4, S0)   # cur_flags
        mips.sw(ZERO, 0x18F8, S0) # eof_drain_banks = 0
        mips.bnez(A1, "pitch_val_ok")
        mips.nop
        mips.ori(A1, ZERO, 0x02AB)
        mips.label("pitch_val_ok")
        mips.sw(A1, 0x18EC, S0) # cur_pitch

        # Compute bank_dur_ms = (2446677 / cur_pitch) >> (stereo ? 1 : 0):
        mips.li(T0, 2446677_u32)
        mips.divu(T0, A1)
        mips.mflo(T2)
        mips.andi(T5, T4, 2)
        mips.beqz(T5, "store_bank_dur")
        mips.nop
        mips.srl(T2, T2, 1)
        mips.label("store_bank_dur")
        mips.sw(T2, 0x18F0, S0) # bank_dur_ms

        mips.ori(T0, ZERO, 1)
        mips.beq(ZERO, ZERO, "prime_and_play_spu2_banks")
        mips.sw(T0, 0x190C, S0) # play_state = 1 (PLAYING)

        # ================= HELPER: seek_stream_bank(A1 = target_bank 32-bit) =================
        mips.label("seek_stream_bank")
        mips.addiu(SP, SP, -64)
        mips.sw(RA, 60, SP)
        mips.sw(S6, 24, SP)
        mips.lw(T0, 0x1900, S0) # cur_track
        mips.move(S6, A1)       # target_bank
        mips.sll(T2, T0, 4)     # cur_track * 16
        mips.addiu(T3, S0, 0x5B20)
        mips.addu(T3, T3, T2)
        mips.lw(T4, 4, T3)        # 32-bit bank_count!
        mips.sw(ZERO, 0x18F8, S0) # clear eof_drain_banks (fills T4 load-delay slot)
        mips.sltu(T5, S6, T4)
        mips.bnez(T5, "seek_bank_in_bounds")
        mips.nop
        mips.move(S6, ZERO)
        mips.label("seek_bank_in_bounds")

        # Set cur_bank_idx = target_bank & print ">>> Seek bank %d\n"
        mips.bal("print_s6_msg")
        mips.addiu(A0, S0, 0x19C8)
        mips.lw(T0, 0x190C, S0)
        mips.sw(S6, 0x1904, S0) # cur_bank_idx = S6 (fills T0 load-delay slot)
        mips.beqz(T0, "prime_spu_epilogue")
        mips.nop

        # ================= HELPER: prime_and_play_spu2_banks =================
        mips.label("prime_and_play_spu2_banks")
        mips.bal("koff_voice0_sub")
        mips.nop

        # Pre-fill Bank A (slot 0) and Bank B (slot 1):
        mips.bal("read_and_dma_bank")
        mips.move(A0, ZERO)
        mips.bal("read_and_dma_bank")
        mips.ori(A0, ZERO, 1)

        # Program Voice 0 (Left/Mono at 0x15000) & Voice 1 (Right at 0x19000) ADSR1/ADSR2/SSA/LSA:
        [0x0300, 0x0302].each do |areg|
          mips.ori(A0, ZERO, areg)
          mips.jalr(S2); mips.ori(A1, ZERO, 0x00FF)
        end
        [0x0400, 0x0402].each do |areg|
          mips.ori(A0, ZERO, areg)
          mips.jalr(S2); mips.ori(A1, ZERO, 0x5FC7)
        end

        mips.lui(S6, 0x0001)
        mips.ori(S6, S6, 0x5000) # 0x15000
        mips.move(A1, S6)
        mips.jalr(S4); mips.ori(A0, ZERO, 0x2040) # Voice 0 SSA
        mips.move(A1, S6)
        mips.jalr(S4); mips.ori(A0, ZERO, 0x2140) # Voice 0 LSA

        mips.addiu(S6, S6, 0x4000) # 0x19000
        mips.move(A1, S6)
        mips.jalr(S4); mips.ori(A0, ZERO, 0x2042) # Voice 1 SSA
        mips.move(A1, S6)
        mips.jalr(S4); mips.ori(A0, ZERO, 0x2142) # Voice 1 LSA

        # Reset refill bank & timer accumulator
        mips.sw(ZERO, 0x1908, S0) # next_refill_bank = 0 (Bank A is first)
        mips.lw(T0, 0x190C, S0)
        mips.ori(T1, ZERO, 2)

        # If play_state == 2 (PAUSED during seek), latch KON with pitch=0 & vol=0 so resume unfreezes cleanly!
        mips.bne(T0, T1, "prime_active_pitch")
        mips.sw(ZERO, 0x1918, S0)
        mips.bal("mute_voice0_sub")
        mips.nop
        mips.beq(ZERO, ZERO, "prime_fire_kon_s3")
        mips.ori(A0, ZERO, 0x1500)

        mips.label("prime_active_pitch")
        mips.bal("set_all_volumes")
        mips.nop
        mips.lw(A1, 0x18EC, S0)
        mips.nop
        mips.jalr(S2); mips.ori(A0, ZERO, 0x0200) # Voice 0 PITCH
        mips.lw(A1, 0x18EC, S0)
        mips.nop
        mips.jalr(S2); mips.ori(A0, ZERO, 0x0202) # Voice 1 PITCH
        mips.ori(A0, ZERO, 0x1500)                # SD_S_KON

        mips.label("prime_fire_kon_s3")
        mips.lw(T0, 0x18F4, S0) # cur_flags
        mips.ori(A1, ZERO, 1)   # default KON Voice 0
        mips.andi(T0, T0, 2)
        mips.beqz(T0, "kon_do_fire")
        mips.nop
        mips.ori(A1, ZERO, 3) # stereo KON Voices 0 + 1 atomically!
        mips.label("kon_do_fire")
        mips.jalr(S3); mips.nop
        mips.jalr(FP); mips.ori(A0, ZERO, 100)
        mips.ori(A0, ZERO, 0x1500)
        mips.jalr(S3); mips.move(A1, ZERO)

        mips.label("prime_spu_epilogue")
        mips.lw(S6, 24, SP)
        mips.lw(RA, 60, SP)
        mips.nop
        mips.jr(RA); mips.addiu(SP, SP, 64)

        mips.resolve!
        engine_bytes = mips.to_slice
        if engine_bytes.size > (0xbd0 - 0x4dc)
          raise "Streaming engine code too large: #{engine_bytes.size} bytes > #{0xbd0 - 0x4dc} bytes max"
        end
        base_elf[text_off + 0x4dc, engine_bytes.size].copy_from(engine_bytes)

        # Hook at 0x0c90 to jump to entry
        base_elf[text_off + 0x0c90, 4].copy_from(Bytes[0x12, 0xFE, 0x11, 0x04]) # bal 0x4dc
        base_elf[text_off + 0x0c94, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])
        base_elf[text_off + 0x0c98, 4].copy_from(Bytes[0xF7, 0xFF, 0x00, 0x10]) # b 0x0c78
        base_elf[text_off + 0x0c9c, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00])

        if audio_data
          # Auto-play startup sound on IRX boot at 0x0c64, then branch immediately to streaming engine at 0x04dc:
          # 0x0c64: bal 0x0170 (play startup chime)
          # 0x0c68: nop
          # 0x0c6c: bal 0x04dc (enter streaming engine)
          # 0x0c70: nop
          base_elf[text_off + 0x0c64, 4].copy_from(Bytes[0x42, 0xFD, 0x11, 0x04]) # bal 0x0170
          base_elf[text_off + 0x0c68, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00]) # nop
          base_elf[text_off + 0x0c6c, 4].copy_from(Bytes[0x1B, 0xFE, 0x11, 0x04]) # bal 0x04dc
          base_elf[text_off + 0x0c70, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00]) # nop
          base_elf[text_off + 0x0c74, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00]) # nop
        else
          # Directly enter streaming engine at 0x04dc on boot:
          base_elf[text_off + 0x0c64, 4].copy_from(Bytes[0x1D, 0xFE, 0x11, 0x04]) # bal 0x04dc
          base_elf[text_off + 0x0c68, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00]) # nop
          base_elf[text_off + 0x0c6c, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00]) # nop
          base_elf[text_off + 0x0c70, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00]) # nop
          base_elf[text_off + 0x0c74, 4].copy_from(Bytes[0x00, 0x00, 0x00, 0x00]) # nop
        end

        base_elf
      end
    end
  end
end
