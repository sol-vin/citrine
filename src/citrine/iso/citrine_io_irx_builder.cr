module Citrine
  module ISO
    # Pure-Crystal MIPS I (R3000A) IOP Relocatable Module (`ET_SCE_IOPRELEXEC = 0xFF80`) Builder.
    # Generates `CIO.IRX` directly from Crystal without external C cross-compilers or binary blobs.
    #
    # Exposes SIF RPC Server `0x8000C170` on a dedicated IOP thread to drive:
    # - DEV9 SPEED ASIC capability & EEPROM MAC discovery (`0xB0000000`)
    # - DEV9 ATA IDE Hard Disk (`0xB0000040` IDENTIFY, LBA28 PIO sector read/write + cache flush)
    # - DEV9 SMAP 10/100 Ethernet MAC & EMAC3 (`0xB0001000` / `0xB0002000` TX/RX Ethernet II frames)
    # - IOP OpenHCI (OHCI 1.0) USB 1.1 Host Controller (`0xBF801600` enumeration, HID Keybd/Mouse, BBB Mass Storage)
    # - IOP i.LINK / FireWire CXD3222 silicon presence probe (`0xBF808400`)
    class CitrineIoIrxBuilder
      RPC_SERVER_ID = 0x8000C170_u32

      # RPC Function Numbers
      CMD_PROBE            =  1
      CMD_ATA_READ         =  2
      CMD_ATA_WRITE        =  3
      CMD_USB_POLL_HID     =  4
      CMD_USB_MSC_READ     =  5
      CMD_USB_MSC_WRITE    =  6
      CMD_NET_TX_RAW       =  7
      CMD_NET_RX_RAW       =  8
      CMD_CDVD_READ        =  9
      CMD_SPU2_UPLOAD      = 10
      CMD_SPU2_VOICE       = 11
      CMD_READ_RTC         = 12
      CMD_CDVD_READ_BULK   = 13
      CMD_SPU2_STEREO_RING = 14

      SRING_LEFT_BASE  = 0x0000C000
      SRING_RIGHT_BASE = 0x00010000

      # MIPS R3000A Registers
      ZERO = 0; AT = 1; V0 = 2; V1 = 3
      A0 = 4; A1 = 5; A2 = 6; A3 = 7
      T0 = 8; T1 = 9; T2 = 10; T3 = 11
      T4 = 12; T5 = 13; T6 = 14; T7 = 15
      S0 = 16; S1 = 17; S2 = 18; S3 = 19
      S4 = 20; S5 = 21; S6 = 22; S7 = 23
      T8 = 24; T9 = 25; GP = 28; SP = 29
      FP = 30; RA = 31

      # ELF Relocation Types (r_sym = 0 base-relative for ET_SCE_IOPRELEXEC)
      R_MIPS_32   = 2_u32
      R_MIPS_26   = 4_u32
      R_MIPS_HI16 = 5_u32
      R_MIPS_LO16 = 6_u32

      private class IrxAsm
        getter words = [] of UInt32
        getter labels = Hash(String, UInt32).new
        getter fixups = [] of Tuple(Int32, String, UInt32) # word_idx, label, r_type
        getter relocs = [] of Tuple(UInt32, UInt32)        # byte_offset, r_type

        def pc : UInt32
          (@words.size * 4).to_u32
        end

        def label(name : String)
          @labels[name] = pc
        end

        def emit(w : UInt32)
          @words << w
        end

        def nop
          emit(0_u32)
        end

        def lui(rt : Int32, imm : Int32)
          emit((0x0F_u32 << 26) | (rt.to_u32 << 16) | (imm.to_u32! & 0xFFFF_u32))
        end

        def ori(rt : Int32, rs : Int32, imm : Int32)
          emit((0x0D_u32 << 26) | (rs.to_u32 << 21) | (rt.to_u32 << 16) | (imm.to_u32! & 0xFFFF_u32))
        end

        def andi(rt : Int32, rs : Int32, imm : Int32)
          emit((0x0C_u32 << 26) | (rs.to_u32 << 21) | (rt.to_u32 << 16) | (imm.to_u32! & 0xFFFF_u32))
        end

        def addiu(rt : Int32, rs : Int32, imm : Int32)
          emit((0x09_u32 << 26) | (rs.to_u32 << 21) | (rt.to_u32 << 16) | (imm.to_u32! & 0xFFFF_u32))
        end

        def sltiu(rt : Int32, rs : Int32, imm : Int32)
          emit((0x0B_u32 << 26) | (rs.to_u32 << 21) | (rt.to_u32 << 16) | (imm.to_u32! & 0xFFFF_u32))
        end

        def addu(rd : Int32, rs : Int32, rt : Int32)
          emit((rs.to_u32 << 21) | (rt.to_u32 << 16) | (rd.to_u32 << 11) | 0x21_u32)
        end

        def subu(rd : Int32, rs : Int32, rt : Int32)
          emit((rs.to_u32 << 21) | (rt.to_u32 << 16) | (rd.to_u32 << 11) | 0x23_u32)
        end

        def and_(rd : Int32, rs : Int32, rt : Int32)
          emit((rs.to_u32 << 21) | (rt.to_u32 << 16) | (rd.to_u32 << 11) | 0x24_u32)
        end

        def or_(rd : Int32, rs : Int32, rt : Int32)
          emit((rs.to_u32 << 21) | (rt.to_u32 << 16) | (rd.to_u32 << 11) | 0x25_u32)
        end

        def xor_(rd : Int32, rs : Int32, rt : Int32)
          emit((rs.to_u32 << 21) | (rt.to_u32 << 16) | (rd.to_u32 << 11) | 0x26_u32)
        end

        def multu(rs : Int32, rt : Int32)
          emit((rs.to_u32 << 21) | (rt.to_u32 << 16) | 0x19_u32)
        end

        def mflo(rd : Int32)
          emit((rd.to_u32 << 11) | 0x12_u32)
        end

        def sltu(rd : Int32, rs : Int32, rt : Int32)
          emit((rs.to_u32 << 21) | (rt.to_u32 << 16) | (rd.to_u32 << 11) | 0x2B_u32)
        end

        def sll(rd : Int32, rt : Int32, sa : Int32)
          emit((rt.to_u32 << 16) | (rd.to_u32 << 11) | ((sa.to_u32 & 0x1F_u32) << 6) | 0x00_u32)
        end

        def srl(rd : Int32, rt : Int32, sa : Int32)
          emit((rt.to_u32 << 16) | (rd.to_u32 << 11) | ((sa.to_u32 & 0x1F_u32) << 6) | 0x02_u32)
        end

        def move(rd : Int32, rs : Int32)
          addu(rd, rs, ZERO)
        end

        def li(rt : Int32, val : UInt32 | Int32)
          u = val.is_a?(Int32) ? (val.to_i64 & 0xFFFFFFFF_i64).to_u32 : val
          if (u & 0xFFFF0000_u32) == 0_u32
            ori(rt, ZERO, u.to_i32)
          elsif (u & 0xFFFF8000_u32) == 0xFFFF8000_u32
            addiu(rt, ZERO, u.to_i32!)
          else
            lui(rt, ((u >> 16) & 0xFFFF_u32).to_i32)
            ori(rt, rt, (u & 0xFFFF_u32).to_i32) if (u & 0xFFFF_u32) != 0_u32
          end
        end

        # Relocatable module-internal address load (paired R_MIPS_HI16 + R_MIPS_LO16)
        def la(rt : Int32, target : String)
          idx_hi = @words.size
          lui(rt, 0)
          idx_lo = @words.size
          addiu(rt, rt, 0)
          @fixups << {idx_hi, target, R_MIPS_HI16}
          @fixups << {idx_lo, target, R_MIPS_LO16}
        end

        def lw(rt : Int32, off : Int32, rs : Int32)
          emit((0x23_u32 << 26) | (rs.to_u32 << 21) | (rt.to_u32 << 16) | (off.to_u32! & 0xFFFF_u32))
        end

        def lhu(rt : Int32, off : Int32, rs : Int32)
          emit((0x25_u32 << 26) | (rs.to_u32 << 21) | (rt.to_u32 << 16) | (off.to_u32! & 0xFFFF_u32))
        end

        def lbu(rt : Int32, off : Int32, rs : Int32)
          emit((0x24_u32 << 26) | (rs.to_u32 << 21) | (rt.to_u32 << 16) | (off.to_u32! & 0xFFFF_u32))
        end

        def sw(rt : Int32, off : Int32, rs : Int32)
          emit((0x2B_u32 << 26) | (rs.to_u32 << 21) | (rt.to_u32 << 16) | (off.to_u32! & 0xFFFF_u32))
        end

        def sh(rt : Int32, off : Int32, rs : Int32)
          emit((0x29_u32 << 26) | (rs.to_u32 << 21) | (rt.to_u32 << 16) | (off.to_u32! & 0xFFFF_u32))
        end

        def sb(rt : Int32, off : Int32, rs : Int32)
          emit((0x28_u32 << 26) | (rs.to_u32 << 21) | (rt.to_u32 << 16) | (off.to_u32! & 0xFFFF_u32))
        end

        def beq(rs : Int32, rt : Int32, target : String)
          idx = @words.size
          emit((0x04_u32 << 26) | (rs.to_u32 << 21) | (rt.to_u32 << 16))
          @fixups << {idx, target, 0_u32}
        end

        def bne(rs : Int32, rt : Int32, target : String)
          idx = @words.size
          emit((0x05_u32 << 26) | (rs.to_u32 << 21) | (rt.to_u32 << 16))
          @fixups << {idx, target, 0_u32}
        end

        def blez(rs : Int32, target : String)
          idx = @words.size
          emit((0x06_u32 << 26) | (rs.to_u32 << 21))
          @fixups << {idx, target, 0_u32}
        end

        def bgtz(rs : Int32, target : String)
          idx = @words.size
          emit((0x07_u32 << 26) | (rs.to_u32 << 21))
          @fixups << {idx, target, 0_u32}
        end

        def bltz(rs : Int32, target : String)
          idx = @words.size
          emit((0x01_u32 << 26) | (rs.to_u32 << 21))
          @fixups << {idx, target, 0_u32}
        end

        def bgez(rs : Int32, target : String)
          idx = @words.size
          emit((0x01_u32 << 26) | (rs.to_u32 << 21) | (0x01_u32 << 16))
          @fixups << {idx, target, 0_u32}
        end

        def b(target : String)
          beq(ZERO, ZERO, target)
        end

        def jal(target : String)
          idx = @words.size
          emit(0x03_u32 << 26)
          @fixups << {idx, target, R_MIPS_26}
        end

        def jr(rs : Int32)
          emit((rs.to_u32 << 21) | 0x08_u32)
        end

        def emit_import_table(lib_name : String, version : UInt32, stubs : Array(Tuple(String, Int32)))
          emit(0x41E00000_u32)
          emit(0_u32)
          emit(version)
          padded = Bytes.new(8, 0_u8)
          raw = lib_name.to_slice
          padded[0, ::Math.min(raw.size, 8)].copy_from(raw[0, ::Math.min(raw.size, 8)])
          emit(IO::ByteFormat::LittleEndian.decode(UInt32, padded[0, 4]))
          emit(IO::ByteFormat::LittleEndian.decode(UInt32, padded[4, 4]))
          stubs.each do |(sym_name, fn_idx)|
            label(sym_name)
            emit(0x03E00008_u32)                                 # jr $ra
            emit(0x24000000_u32 | (fn_idx.to_u32! & 0xFFFF_u32)) # addiu $zero, $zero, fn_idx
          end
          emit(0_u32)
          emit(0_u32)
        end

        def resolve!(bss_labels : Hash(String, UInt32))
          all_labels = @labels.merge(bss_labels)
          @fixups.each do |(w_idx, name, rtype)|
            tgt = all_labels[name]? || raise "CIO.IRX unresolved label '#{name}'"
            byte_off = (w_idx * 4).to_u32
            w = @words[w_idx]
            case rtype
            when 0_u32 # PC-relative 16-bit branch (no ELF relocation needed!)
              rel = (tgt.to_i32 - (byte_off.to_i32 + 4)) >> 2
              @words[w_idx] = (w & 0xFFFF0000_u32) | (rel.to_u32! & 0xFFFF_u32)
            when R_MIPS_26
              @words[w_idx] = (w & 0xFC000000_u32) | ((tgt >> 2) & 0x03FFFFFF_u32)
              @relocs << {byte_off, R_MIPS_26}
            when R_MIPS_HI16
              # MIPS REL ABI: hi16 accounts for signed lo16 sign-extension!
              hi = (tgt + 0x8000_u32) >> 16
              @words[w_idx] = (w & 0xFFFF0000_u32) | (hi & 0xFFFF_u32)
              @relocs << {byte_off, R_MIPS_HI16}
            when R_MIPS_LO16
              lo = tgt & 0xFFFF_u32
              @words[w_idx] = (w & 0xFFFF0000_u32) | lo
              @relocs << {byte_off, R_MIPS_LO16}
            end
          end
        end
      end

      @@cached_irx : Bytes? = nil

      def self.build : Bytes
        if cached = @@cached_irx
          return cached
        end

        a = IrxAsm.new

        # =====================================================================
        # 1. Helper: Short busy-wait delay (`delay_loops`: A0 = loop count)
        # =====================================================================
        a.label("cio_delay")
        a.blez(A0, "cio_delay_done")
        a.nop
        a.label("cio_delay_loop")
        a.addiu(A0, A0, -1)
        a.bgtz(A0, "cio_delay_loop")
        a.nop
        a.label("cio_delay_done")
        a.jr(RA)
        a.nop

        # =====================================================================
        # 2. Helper: ATA Wait Not-BSY (`ata_wait_ready`: A0 = base 0xB4000000 -> V0 = status or -1)
        # =====================================================================
        a.label("ata_wait_ready")
        a.li(T6, 2_000_000)
        a.label("ata_wr_loop")
        a.lhu(V0, 0x5C, A0) # ATA_R_ALT_STATUS (reads status without clearing IRQ)
        a.nop
        a.andi(T7, V0, 0x80) # BSY
        a.beq(T7, ZERO, "ata_wr_ok")
        a.nop
        a.addiu(T6, T6, -1)
        a.bgtz(T6, "ata_wr_loop")
        a.nop
        a.addiu(V0, ZERO, -1)
        a.label("ata_wr_ok")
        a.jr(RA)
        a.nop

        # =====================================================================
        # 3. Helper: SMAP Hardware Init (`smap_hw_init`: idempotent)
        # =====================================================================
        a.label("smap_hw_init")
        a.addiu(SP, SP, -16)
        a.sw(RA, 12, SP)
        a.la(T0, "bss_smap_inited")
        a.lw(T1, 0, T0)
        a.nop
        a.bne(T1, ZERO, "smap_init_ret")
        a.nop
        a.ori(T1, ZERO, 1)
        a.sw(T1, 0, T0)

        a.lui(T0, 0xB000)
        # Clear BD_MODE & INTR (leave TX/RX FIFO pointers at power-on 0 so bss_tx_fifo_ptr stays in lockstep!)
        a.sb(ZERO, 0x1000, T0)
        a.ori(T1, ZERO, 0x7F)
        a.sh(T1, 0x1028, T0) # clear INTR

        # Initialize all 64 TX BDs (0x3000..0x31FF) to 0 and 64 RX BDs (0x3200..0x33FF) to EMPTY (0x8000)
        a.ori(T2, T0, 0x3000)
        a.ori(T3, ZERO, 64)
        a.label("smap_txbd_clr")
        a.sh(ZERO, 0, T2)
        a.sh(ZERO, 2, T2)
        a.sh(ZERO, 4, T2)
        a.sh(ZERO, 6, T2)
        a.addiu(T2, T2, 8)
        a.addiu(T3, T3, -1)
        a.bgtz(T3, "smap_txbd_clr")
        a.nop

        a.ori(T2, T0, 0x3200)
        a.ori(T3, ZERO, 64)
        a.li(T4, 0x8000) # SMAP_BD_RX_EMPTY
        a.label("smap_rxbd_init")
        a.sh(T4, 0, T2)
        a.sh(ZERO, 2, T2)
        a.sh(ZERO, 4, T2)
        a.sh(ZERO, 6, T2)
        a.addiu(T2, T2, 8)
        a.addiu(T3, T3, -1)
        a.bgtz(T3, "smap_rxbd_init")
        a.nop

        # Reset & enable EMAC3 (Big-Endian 16-bit halfword pair writes: hi16 at +0, lo16 at +2!)
        # MODE0 (0x2000): SRST = 0x20000000 -> hi16 = 0x2000
        a.ori(T1, ZERO, 0x2000)
        a.sh(T1, 0x2000, T0)
        a.sh(ZERO, 0x2002, T0)
        a.li(A0, 1000)
        a.jal("cio_delay")
        a.nop

        a.lui(T0, 0xB000)
        # RxMODE (0x2018): RPF(0x8000) | Runt(0x1000) | Broadcast(0x0200) | Individual(0x0800) | Promisc(0x4000) = hi16 0xDC00
        a.li(T1, 0xDC00)
        a.sh(T1, 0x2018, T0)
        a.sh(ZERO, 0x201A, T0)

        # MODE0 (0x2000): TXE(0x8000) | RXE(0x4000) = hi16 0xC000
        a.li(T1, 0xC000)
        a.sh(T1, 0x2000, T0)
        a.sh(ZERO, 0x2002, T0)

        a.label("smap_init_ret")
        a.lw(RA, 12, SP)
        a.nop
        a.jr(RA)
        a.addiu(SP, SP, 16)

        # =====================================================================
        # 4. Helper: OHCI Submit Single Control or Bulk/Interrupt TD
        #    Inputs:
        #      A0 = ed_info (dev_addr | (ep << 7) | (dir << 11) | (lowspeed << 13) | (mps << 16))
        #      A1 = td_flags (rounding(1<<18) | dp_pid(setup=0,out=1<<19,in=2<<19) | toggle(2<<24 | t<<24))
        #      A2 = buf_phys (0 if ZLP, else physical IOP RAM addr)
        #      A3 = buf_len  (0..4096)
        #      16(SP) = list_kind (0 = Control list, 1 = Bulk list)
        #    Returns V0 = OHCI completion code (0 = NoError, >0 or -1 = error)
        # =====================================================================
        a.label("ohci_exec_td")
        a.addiu(SP, SP, -24)
        a.sw(RA, 20, SP)
        a.sw(S0, 16, SP)
        a.lw(S0, 40, SP) # caller's 16(SP) = list_kind

        # Access bss_ohci_area via uncached KSEG1 (| 0xA0000000) and physical (& 0x1FFFFFFF)
        a.la(T0, "bss_ohci_ed")
        a.li(T1, 0x1FFFFFFF)
        a.and_(T2, T0, T1) # T2 = ed_phys
        a.lui(T3, 0xA000)
        a.or_(T0, T2, T3) # T0 = ed_uncached
        # Layout at ed_uncached:
        #   +0x00..+0x0F: ED (16B)
        #   +0x10..+0x1F: Active TD (16B)
        #   +0x20..+0x2F: Tail Dummy TD (16B)
        a.addiu(T4, T2, 0x10) # td_phys
        a.addiu(T5, T2, 0x20) # tail_phys

        # Zero Tail TD (+0x20)
        a.sw(ZERO, 0x20, T0)
        a.sw(ZERO, 0x24, T0)
        a.sw(ZERO, 0x28, T0)
        a.sw(ZERO, 0x2C, T0)

        # Populate Active TD (+0x10):
        #   +0x10: td_flags | 0xF0000000 (CC = NotAccessed = 0xF)
        #   +0x14: cbp = (buf_len > 0 ? buf_phys : 0)
        #   +0x18: nextTD = tail_phys
        #   +0x1C: be  = (buf_len > 0 ? buf_phys + buf_len - 1 : 0)
        a.lui(T6, 0xF000)
        a.or_(T6, A1, T6)
        a.sw(T6, 0x10, T0)
        a.sw(T5, 0x18, T0)
        a.blez(A3, "ohci_td_zlp")
        a.nop
        a.sw(A2, 0x14, T0)
        a.addu(T7, A2, A3)
        a.addiu(T7, T7, -1)
        a.sw(T7, 0x1C, T0)
        a.b("ohci_ed_setup")
        a.nop
        a.label("ohci_td_zlp")
        a.sw(ZERO, 0x14, T0)
        a.sw(ZERO, 0x1C, T0)

        # Populate ED (+0x00): info=A0, tailP=tail_phys, headP=td_phys, nextED=0
        a.label("ohci_ed_setup")
        a.sw(A0, 0x00, T0)
        a.sw(T5, 0x04, T0)
        a.sw(T4, 0x08, T0)
        a.sw(ZERO, 0x0C, T0)

        a.lui(T1, 0xBF80)
        a.ori(T1, T1, 0x1600) # OHCI base 0xBF801600
        a.bne(S0, ZERO, "ohci_kick_bulk")
        a.nop
        # Control list: HcControlHeadED (0x20) = ed_phys, HcControl |= CLE(0x10)|OPER(0x80), HcCommandStatus = CLF(0x02)
        a.sw(T2, 0x20, T1)
        a.sw(ZERO, 0x24, T1)
        a.ori(T6, ZERO, 0x90)
        a.sw(T6, 0x04, T1)
        a.ori(T6, ZERO, 0x02)
        a.sw(T6, 0x08, T1)
        a.b("ohci_poll_td")
        a.nop

        a.label("ohci_kick_bulk")
        # Bulk list: HcBulkHeadED (0x28) = ed_phys, HcControl |= BLE(0x20)|OPER(0x80), HcCommandStatus = BLF(0x04)
        a.sw(T2, 0x28, T1)
        a.sw(ZERO, 0x2C, T1)
        a.ori(T6, ZERO, 0xA0)
        a.sw(T6, 0x04, T1)
        a.ori(T6, ZERO, 0x04)
        a.sw(T6, 0x08, T1)

        a.label("ohci_poll_td")
        a.li(T7, 150_000)
        a.label("ohci_poll_loop")
        # Check if ED headP & ~0xF == tail_phys OR TD CC != 0xF OR HALTED(bit 0 of headP)
        a.lw(T8, 0x10, T0) # TD control
        a.nop
        a.srl(V0, T8, 28) # CC (0..15)
        a.ori(T9, ZERO, 0x0F)
        a.bne(V0, T9, "ohci_td_done")
        a.nop
        a.lw(T8, 0x08, T0) # ED headP
        a.nop
        a.andi(T9, T8, 1) # Halted?
        a.bne(T9, ZERO, "ohci_td_halted")
        a.nop
        a.addiu(T7, T7, -1)
        a.bgtz(T7, "ohci_poll_loop")
        a.nop
        a.addiu(V0, ZERO, -1)
        a.b("ohci_td_cleanup")
        a.nop

        a.label("ohci_td_halted")
        a.addiu(V0, ZERO, -2)

        a.label("ohci_td_done")
        a.label("ohci_td_cleanup")
        # Disable CLE/BLE list pointers cleanly before returning
        a.ori(T6, ZERO, 0x80)
        a.sw(T6, 0x04, T1)
        a.sw(ZERO, 0x20, T1)
        a.sw(ZERO, 0x28, T1)

        a.lw(S0, 16, SP)
        a.lw(RA, 20, SP)
        a.nop
        a.jr(RA)
        a.addiu(SP, SP, 24)

        # =====================================================================
        # 5. Helper: OHCI Control Transfer (`ohci_ctrl_xfer`)
        #    A0 = dev_ed_base (dev_addr | speed_and_mps_bits: e.g. 0x00400000 FS or 0x00082000 LS)
        #    A1 = setup_8bytes_phys
        #    A2 = data_phys (0 if no data stage)
        #    A3 = data_len  (0..64)
        #    Returns V0 = 0 on success
        # =====================================================================
        a.label("ohci_ctrl_xfer")
        a.addiu(SP, SP, -40)
        a.sw(RA, 36, SP)
        a.sw(S0, 32, SP)
        a.sw(S1, 28, SP)
        a.sw(S2, 24, SP)
        a.sw(S3, 20, SP)

        a.move(S0, A0)
        a.move(S1, A1)
        a.move(S2, A2)
        a.move(S3, A3)

        # Stage 1: SETUP (PID=0, toggle=DATA0 = 0x02000000)
        a.move(A0, S0)
        a.lui(A1, 0x0204) # toggle DATA0 (0x02000000) | rounding (0x00040000)
        a.move(A2, S1)
        a.ori(A3, ZERO, 8)
        a.sw(ZERO, 16, SP)
        a.jal("ohci_exec_td")
        a.nop
        a.bne(V0, ZERO, "ohci_ctrl_ret")
        a.nop

        # Stage 2: Optional DATA (if S3 > 0)
        a.blez(S3, "ohci_ctrl_status_in")
        a.nop
        # Inspect bmRequestType bit 7 (0x80 = Device-to-Host IN, 0x00 = OUT)
        a.lui(T0, 0xA000)
        a.or_(T0, S1, T0)
        a.lbu(T1, 0, T0)
        a.nop
        a.andi(T1, T1, 0x80)
        a.beq(T1, ZERO, "ohci_ctrl_data_out")
        a.nop

        # DATA IN (PID = 2 << 19 = 0x00100000, DATA1 = 0x03000000, rounding = 0x00040000 -> 0x03140000)
        a.move(A0, S0)
        a.lui(A1, 0x0314)
        a.move(A2, S2)
        a.move(A3, S3)
        a.sw(ZERO, 16, SP)
        a.jal("ohci_exec_td")
        a.nop
        a.bne(V0, ZERO, "ohci_ctrl_ret")
        a.nop
        # Status stage after DATA IN is ZLP OUT (PID = 1 << 19 = 0x00080000, DATA1 = 0x03000000 -> 0x03080000)
        a.move(A0, S0)
        a.lui(A1, 0x0308)
        a.move(A2, ZERO)
        a.move(A3, ZERO)
        a.sw(ZERO, 16, SP)
        a.jal("ohci_exec_td")
        a.nop
        a.b("ohci_ctrl_ret")
        a.nop

        a.label("ohci_ctrl_data_out")
        a.move(A0, S0)
        a.lui(A1, 0x030C)
        a.move(A2, S2)
        a.move(A3, S3)
        a.sw(ZERO, 16, SP)
        a.jal("ohci_exec_td")
        a.nop
        a.bne(V0, ZERO, "ohci_ctrl_ret")
        a.nop

        a.label("ohci_ctrl_status_in")
        # Status stage after no-data / DATA OUT is ZLP IN (0x03140000)
        a.move(A0, S0)
        a.lui(A1, 0x0314)
        a.move(A2, ZERO)
        a.move(A3, ZERO)
        a.sw(ZERO, 16, SP)
        a.jal("ohci_exec_td")
        a.nop

        a.label("ohci_ctrl_ret")
        a.lw(S3, 20, SP)
        a.lw(S2, 24, SP)
        a.lw(S1, 28, SP)
        a.lw(S0, 32, SP)
        a.lw(RA, 36, SP)
        a.nop
        a.jr(RA)
        a.addiu(SP, SP, 40)

        # =====================================================================
        # 6. Helper: OHCI Init & Root Hub Enumeration (`ohci_hw_init_and_enum`)
        #    Resets OHCI once, powers ports 0 & 1, enumerates connected HID/MSC devices!
        # =====================================================================
        a.label("ohci_hw_init_and_enum")
        a.addiu(SP, SP, -40)
        a.sw(RA, 36, SP)
        a.sw(S0, 32, SP)
        a.sw(S1, 28, SP)
        a.sw(S2, 24, SP)

        a.la(T0, "bss_ohci_inited")
        a.lw(T1, 0, T0)
        a.nop
        a.bne(T1, ZERO, "ohci_init_done")
        a.nop
        a.ori(T1, ZERO, 1)
        a.sw(T1, 0, T0)

        a.lui(S0, 0xBF80)
        a.ori(S0, S0, 0x1600) # OHCI MMIO 0xBF801600
        a.lw(T2, 0x00, S0)    # HcRevision
        a.nop
        a.andi(T2, T2, 0xFF)
        a.ori(T3, ZERO, 0x10)
        a.bne(T2, T3, "ohci_init_done")
        a.nop

        # Software reset OHCI (HCR = 1)
        a.ori(T2, ZERO, 1)
        a.sw(T2, 0x08, S0)
        a.li(A0, 10000)
        a.jal("cio_delay")
        a.nop

        # Setup 256-byte aligned HCCA in bss_ohci_hcca (round up +255 & ~255) & zero via KSEG1
        a.la(T0, "bss_ohci_hcca")
        a.addiu(T0, T0, 255)
        a.li(T1, 0x1FFFFF00)
        a.and_(T0, T0, T1) # T0 = 256B-aligned physical HCCA
        a.lui(T2, 0xA000)
        a.or_(T2, T0, T2)
        a.ori(T3, ZERO, 64)
        a.label("ohci_zero_hcca")
        a.sw(ZERO, 0, T2)
        a.addiu(T2, T2, 4)
        a.addiu(T3, T3, -1)
        a.bgtz(T3, "ohci_zero_hcca")
        a.nop

        a.sw(T0, 0x18, S0) # HcHCCA
        a.li(T2, 0x27782EDF)
        a.sw(T2, 0x34, S0) # HcFmInterval
        a.ori(T2, ZERO, 0x80)
        a.sw(T2, 0x04, S0) # HcControl = USB_OPERATIONAL
        a.lui(T2, 0x0001)
        a.sw(T2, 0x50, S0) # HcRhStatus = SetGlobalPower (LPSC)
        a.li(A0, 50000)
        a.jal("cio_delay")
        a.nop

        # Check Root Hub Port 0 (0x54) and Port 1 (0x58)
        a.move(S1, ZERO) # port_idx = 0..1
        a.label("ohci_port_loop")
        a.sltiu(T0, S1, 2)
        a.beq(T0, ZERO, "ohci_init_done")
        a.nop
        a.sll(T1, S1, 2)
        a.addu(T1, S0, T1)
        a.lw(T2, 0x54, T1) # HcRhPortStatus[port]
        a.nop
        a.andi(T3, T2, 0x01) # CCS connected?
        a.beq(T3, ZERO, "ohci_port_next")
        a.nop

        # Reset port (PRS = 0x10) and wait until PRS bit clears (~10 ms in OHCI)
        a.ori(T3, ZERO, 0x10)
        a.sw(T3, 0x54, T1)
        a.li(T4, 300_000)
        a.label("ohci_wait_prs")
        a.lw(T2, 0x54, T1)
        a.nop
        a.andi(T3, T2, 0x10)
        a.beq(T3, ZERO, "ohci_prs_done")
        a.nop
        a.addiu(T4, T4, -1)
        a.bgtz(T4, "ohci_wait_prs")
        a.nop
        a.label("ohci_prs_done")
        a.lui(T3, 0x0010)
        a.ori(T3, T3, 0x0002)
        a.sw(T3, 0x54, T1)
        a.lw(T2, 0x54, T1)
        a.nop
        a.andi(T3, T2, 0x0200)
        a.beq(T3, ZERO, "ohci_port_fs")
        a.nop
        a.li(S2, 0x00082000_u32)
        a.b("ohci_port_recover")
        a.nop
        a.label("ohci_port_fs")
        a.lui(S2, 0x0040)
        a.label("ohci_port_recover")
        a.li(A0, 50_000)
        a.jal("cio_delay")
        a.nop

        # Prepare setup/data buffers in bss_usb_scratch (physical & uncached)
        a.la(T0, "bss_usb_scratch")
        a.li(T1, 0x1FFFFFFF)
        a.and_(T4, T0, T1) # setup_phys (+0), desc_phys (+16)
        a.lui(T2, 0xA000)
        a.or_(T5, T4, T2) # setup_uncached

        # SET_ADDRESS(addr = port_idx + 1): 00 05 <addr> 00 00 00 00 00
        a.addiu(T6, S1, 1)
        a.sb(ZERO, 0, T5)
        a.ori(T7, ZERO, 5)
        a.sb(T7, 1, T5)
        a.sb(T6, 2, T5)
        a.sb(ZERO, 3, T5)
        a.sw(ZERO, 4, T5)
        a.move(A0, S2)
        a.move(A1, T4)
        a.move(A2, ZERO)
        a.move(A3, ZERO)
        a.jal("ohci_ctrl_xfer")
        a.nop
        a.bne(V0, ZERO, "ohci_port_next")
        a.nop

        a.li(A0, 20_000)
        a.jal("cio_delay")
        a.nop

        # GET_DESCRIPTOR(CONFIGURATION, 36 bytes): 80 06 00 02 00 00 24 00
        a.la(T0, "bss_usb_scratch")
        a.li(T1, 0x1FFFFFFF)
        a.and_(T4, T0, T1)
        a.lui(T2, 0xA000)
        a.or_(T5, T4, T2)
        a.ori(T7, ZERO, 0x80)
        a.sb(T7, 0, T5)
        a.ori(T7, ZERO, 0x06)
        a.sb(T7, 1, T5)
        a.sb(ZERO, 2, T5)
        a.ori(T7, ZERO, 0x02)
        a.sb(T7, 3, T5)
        a.sh(ZERO, 4, T5)
        a.ori(T7, ZERO, 36)
        a.sh(T7, 6, T5)

        a.addiu(A0, S1, 1)
        a.or_(A0, A0, S2)
        a.move(A1, T4)
        a.addiu(A2, T4, 16)
        a.ori(A3, ZERO, 36)
        a.jal("ohci_ctrl_xfer")
        a.nop
        a.bne(V0, ZERO, "ohci_port_next")
        a.nop

        # SET_CONFIGURATION(1): 00 09 01 00 00 00 00 00
        a.la(T0, "bss_usb_scratch")
        a.li(T1, 0x1FFFFFFF)
        a.and_(T4, T0, T1)
        a.lui(T2, 0xA000)
        a.or_(T5, T4, T2)
        a.sb(ZERO, 0, T5)
        a.ori(T7, ZERO, 0x09)
        a.sb(T7, 1, T5)
        a.ori(T7, ZERO, 0x01)
        a.sb(T7, 2, T5)
        a.sb(ZERO, 3, T5)
        a.sw(ZERO, 4, T5)
        a.addiu(A0, S1, 1)
        a.or_(A0, A0, S2)
        a.move(A1, T4)
        a.move(A2, ZERO)
        a.move(A3, ZERO)
        a.jal("ohci_ctrl_xfer")
        a.nop

        # Inspect Interface Descriptor at desc_uncached (+16 + 9 = +25):
        #   +5 (+30): bInterfaceClass (0x03 = HID, 0x08 = Mass Storage!)
        #   +7 (+32): bInterfaceProtocol (for HID: 1 = Keyboard, 2 = Mouse!)
        #   Endpoint 0 at +16+18 (+34), Endpoint 1 at +16+25 (+41): +2 = bEndpointAddress
        a.la(T0, "bss_usb_scratch")
        a.lui(T2, 0xA000)
        a.or_(T5, T0, T2)
        a.lbu(T6, 30, T5)  # bInterfaceClass
        a.lbu(T7, 32, T5)  # bInterfaceProtocol
        a.addiu(T8, S1, 1) # dev_addr

        a.ori(T9, ZERO, 0x08) # Mass Storage Class?
        a.beq(T6, T9, "ohci_found_msc")
        a.nop
        a.ori(T9, ZERO, 0x03) # HID Class?
        a.bne(T6, T9, "ohci_port_next")
        a.nop

        a.andi(T9, S2, 0x2000)
        a.or_(T8, T8, T9)
        a.lbu(T3, 36, T5) # ep_addr (& 0x0F)
        a.nop
        a.andi(T3, T3, 0x0F)
        a.ori(T9, ZERO, 2)
        a.beq(T7, T9, "ohci_found_mouse")
        a.nop
        a.la(T0, "bss_usb_kbd_addr")
        a.sw(T8, 0, T0)
        a.sw(T3, 4, T0)
        a.b("ohci_port_next")
        a.nop

        a.label("ohci_found_mouse")
        a.la(T0, "bss_usb_mouse_addr")
        a.sw(T8, 0, T0)
        a.sw(T3, 4, T0)
        a.b("ohci_port_next")
        a.nop

        a.label("ohci_found_msc")
        # Extract Bulk-IN and Bulk-OUT endpoint numbers from EPs at +34 (+2 = +36) and +41 (+2 = +43)
        a.la(T0, "bss_usb_msc_addr")
        a.sw(T8, 0, T0)
        a.lbu(T3, 36, T5)
        a.lbu(T4, 43, T5)
        a.nop
        a.andi(T6, T3, 0x80)
        a.beq(T6, ZERO, "ohci_msc_ep0_out")
        a.nop
        # EP0 is IN, EP1 is OUT
        a.andi(T3, T3, 0x0F)
        a.andi(T4, T4, 0x0F)
        a.sw(T3, 4, T0) # bulk_in_ep
        a.sw(T4, 8, T0) # bulk_out_ep
        a.b("ohci_msc_read_cap")
        a.nop

        a.label("ohci_msc_ep0_out")
        a.andi(T3, T3, 0x0F)
        a.andi(T4, T4, 0x0F)
        a.sw(T4, 4, T0) # bulk_in_ep
        a.sw(T3, 8, T0) # bulk_out_ep

        # Query SCSI READ_CAPACITY(10) (opcode 0x25, 8 bytes response -> last_lba BE32 + block_len BE32)
        a.label("ohci_msc_read_cap")
        a.ori(A0, ZERO, 0x25) # READ_CAPACITY(10)
        a.move(A1, ZERO)
        a.move(A2, ZERO)
        a.la(T1, "bss_usb_scratch")
        a.li(T2, 0x1FFFFFFF)
        a.and_(A3, T1, T2)
        a.addiu(A3, A3, 64)
        a.jal("ohci_msc_cmd")
        a.nop
        a.bne(V0, ZERO, "ohci_port_next")
        a.nop
        a.la(T1, "bss_usb_scratch")
        a.lui(T2, 0xA000)
        a.or_(T1, T1, T2)
        a.lbu(T3, 64, T1)
        a.lbu(T4, 65, T1)
        a.lbu(T5, 66, T1)
        a.lbu(T6, 67, T1)
        a.nop
        a.sll(T3, T3, 24)
        a.sll(T4, T4, 16)
        a.sll(T5, T5, 8)
        a.or_(T3, T3, T4)
        a.or_(T3, T3, T5)
        a.or_(T3, T3, T6)
        # SBC-3 devices return odd (total_sectors - 1), whereas PCSX2 usb-msd returns even (file_size / 512)
        a.andi(T4, T3, 1)
        a.addu(T3, T3, T4)
        a.la(T0, "bss_usb_msc_addr")
        a.sw(T3, 12, T0)

        a.label("ohci_port_next")
        a.addiu(S1, S1, 1)
        a.b("ohci_port_loop")
        a.nop

        a.label("ohci_init_done")
        a.lw(S2, 24, SP)
        a.lw(S1, 28, SP)
        a.lw(S0, 32, SP)
        a.lw(RA, 36, SP)
        a.nop
        a.jr(RA)
        a.addiu(SP, SP, 40)

        # =====================================================================
        # 7. Helper: USB Bulk-Only Mass Storage Command (`ohci_msc_cmd`)
        #    A0 = scsi_opcode (0x25 = READ_CAPACITY, 0x28 = READ_10, 0x2A = WRITE_10)
        #    A1 = lba
        #    A2 = sector_count (0 for READ_CAPACITY)
        #    A3 = data_phys_addr
        #    Returns V0 = 0 on success
        # =====================================================================
        a.label("ohci_msc_cmd")
        a.addiu(SP, SP, -48)
        a.sw(RA, 44, SP)
        a.sw(S0, 40, SP)
        a.sw(S1, 36, SP)
        a.sw(S2, 32, SP)
        a.sw(S3, 28, SP)
        a.sw(S4, 24, SP)

        a.move(S0, A0) # opcode
        a.move(S1, A1) # lba
        a.move(S2, A2) # count
        a.move(S3, A3) # data_phys

        a.la(T0, "bss_usb_msc_addr")
        a.lw(T1, 0, T0) # dev_addr
        a.nop
        a.blez(T1, "msc_fail")
        a.nop

        # Build 31-byte CBW at bss_usb_cbw (uncached)
        a.la(T2, "bss_usb_cbw")
        a.li(T3, 0x1FFFFFFF)
        a.and_(S4, T2, T3) # cbw_phys
        a.lui(T3, 0xA000)
        a.or_(T2, S4, T3) # cbw_uncached

        # Zero 32 bytes
        a.sw(ZERO, 0, T2)
        a.sw(ZERO, 4, T2)
        a.sw(ZERO, 8, T2)
        a.sw(ZERO, 12, T2)
        a.sw(ZERO, 16, T2)
        a.sw(ZERO, 20, T2)
        a.sw(ZERO, 24, T2)
        a.sw(ZERO, 28, T2)

        # dCBWSignature = 0x43425355 ("USBC"), dCBWTag = ++tag
        a.li(T3, 0x43425355_u32)
        a.sw(T3, 0, T2)
        a.lw(T4, 16, T0)
        a.nop
        a.addiu(T4, T4, 1)
        a.sw(T4, 16, T0)
        a.sw(T4, 4, T2)

        # xfer_len: 8 for 0x25, else S2 * 512; bmCBWFlags: 0x00 for WRITE(0x2A), else 0x80
        a.ori(T5, ZERO, 0x25)
        a.bne(S0, T5, "msc_len_rw")
        a.nop
        a.ori(T6, ZERO, 8)
        a.ori(T7, ZERO, 0x80)
        a.ori(T8, ZERO, 10)
        a.b("msc_fill_cdb")
        a.nop

        a.label("msc_len_rw")
        a.sll(T6, S2, 9) # count * 512
        a.ori(T5, ZERO, 0x2A)
        a.beq(S0, T5, "msc_dir_out")
        a.nop
        a.ori(T7, ZERO, 0x80)
        a.b("msc_dir_set")
        a.nop
        a.label("msc_dir_out")
        a.move(T7, ZERO)
        a.label("msc_dir_set")
        a.ori(T8, ZERO, 10)

        a.label("msc_fill_cdb")
        a.sw(T6, 8, T2)  # dCBWDataTransferLength
        a.sb(T7, 12, T2) # bmCBWFlags
        a.sb(ZERO, 13, T2)
        a.sb(T8, 14, T2) # bCBWCBLength = 10
        a.sb(S0, 15, T2) # CDB[0] = opcode
        # CDB[2..5] = LBA big-endian, CDB[7..8] = count big-endian
        a.srl(T5, S1, 24)
        a.sb(T5, 17, T2)
        a.srl(T5, S1, 16)
        a.sb(T5, 18, T2)
        a.srl(T5, S1, 8)
        a.sb(T5, 19, T2)
        a.sb(S1, 20, T2)
        a.srl(T5, S2, 8)
        a.sb(T5, 22, T2)
        a.sb(S2, 23, T2)

        # 1) Bulk-OUT CBW (31 bytes) with toggle tracking at 24(T0)
        a.la(T0, "bss_usb_msc_addr")
        a.lw(T1, 0, T0)  # dev_addr
        a.lw(T3, 8, T0)  # bulk_out_ep
        a.lw(T4, 24, T0) # out_toggle (0 or 1)
        a.nop
        a.sll(T3, T3, 7)
        a.or_(A0, T1, T3)
        a.lui(T5, 0x0040) # mps = 64
        a.or_(A0, A0, T5)
        a.ori(T5, ZERO, 2)
        a.or_(T5, T5, T4)
        a.sll(A1, T5, 24)
        a.lui(T5, 0x000C) # OUT (1<<19) | rounding (1<<18)
        a.or_(A1, A1, T5)
        # flip out_toggle: 1 - T4
        a.ori(T5, ZERO, 1)
        a.subu(T4, T5, T4)
        a.sw(T4, 24, T0)
        a.move(A2, S4)
        a.ori(A3, ZERO, 31)
        a.ori(T5, ZERO, 1)
        a.sw(T5, 16, SP)
        a.jal("ohci_exec_td")
        a.nop
        a.bne(V0, ZERO, "msc_fail")
        a.nop

        # 2) Data stage in 64-byte chunks? Wait: OHCI Single TD supports up to 4096 bytes (one full 4KB page) automatically!
        # Since S3 is inside our 4KB aligned buffer, one single OHCI TD transfers up to 4096 bytes across multiple 64B USB packets!
        a.la(T0, "bss_usb_msc_addr")
        a.lw(T1, 0, T0)
        a.ori(T5, ZERO, 0x25)
        a.bne(S0, T5, "msc_data_len_sec")
        a.nop
        a.ori(A3, ZERO, 8)
        a.b("msc_data_in")
        a.nop
        a.label("msc_data_len_sec")
        a.sll(A3, S2, 9)
        a.blez(A3, "msc_csw")
        a.nop
        a.ori(T5, ZERO, 0x2A)
        a.beq(S0, T5, "msc_data_out")
        a.nop

        a.label("msc_data_in")
        a.lw(T3, 4, T0)  # bulk_in_ep
        a.lw(T4, 20, T0) # in_toggle
        a.nop
        # Num 64B packets = (A3 + 63) >> 6; if odd, toggle flips!
        a.addiu(T6, A3, 63)
        a.srl(T6, T6, 6)
        a.andi(T6, T6, 1)
        a.beq(T6, ZERO, "msc_in_tog_same")
        a.nop
        a.ori(T7, ZERO, 1)
        a.subu(T8, T7, T4)
        a.sw(T8, 20, T0)
        a.label("msc_in_tog_same")
        a.sll(T3, T3, 7)
        a.or_(A0, T1, T3)
        a.lui(T5, 0x0040)
        a.or_(A0, A0, T5)
        a.ori(T5, ZERO, 2)
        a.or_(T5, T5, T4)
        a.sll(A1, T5, 24)
        a.lui(T5, 0x0014) # IN (2<<19) | rounding (1<<18)
        a.or_(A1, A1, T5)
        a.move(A2, S3)
        a.ori(T5, ZERO, 1)
        a.sw(T5, 16, SP)
        a.jal("ohci_exec_td")
        a.nop
        a.bne(V0, ZERO, "msc_fail")
        a.nop
        a.b("msc_csw")
        a.nop

        a.label("msc_data_out")
        a.lw(T3, 8, T0)  # bulk_out_ep
        a.lw(T4, 24, T0) # out_toggle
        a.nop
        a.addiu(T6, A3, 63)
        a.srl(T6, T6, 6)
        a.andi(T6, T6, 1)
        a.beq(T6, ZERO, "msc_out_tog_same")
        a.nop
        a.ori(T7, ZERO, 1)
        a.subu(T8, T7, T4)
        a.sw(T8, 24, T0)
        a.label("msc_out_tog_same")
        a.sll(T3, T3, 7)
        a.or_(A0, T1, T3)
        a.lui(T5, 0x0040)
        a.or_(A0, A0, T5)
        a.ori(T5, ZERO, 2)
        a.or_(T5, T5, T4)
        a.sll(A1, T5, 24)
        a.lui(T5, 0x000C)
        a.or_(A1, A1, T5)
        a.move(A2, S3)
        a.ori(T5, ZERO, 1)
        a.sw(T5, 16, SP)
        a.jal("ohci_exec_td")
        a.nop
        a.bne(V0, ZERO, "msc_fail")
        a.nop

        # 3) Bulk-IN CSW (13 bytes at cbw_phys + 32)
        a.label("msc_csw")
        a.la(T0, "bss_usb_msc_addr")
        a.lw(T1, 0, T0)
        a.lw(T3, 4, T0)  # bulk_in_ep
        a.lw(T4, 20, T0) # in_toggle
        a.nop
        a.ori(T7, ZERO, 1)
        a.subu(T8, T7, T4)
        a.sw(T8, 20, T0)
        a.sll(T3, T3, 7)
        a.or_(A0, T1, T3)
        a.lui(T5, 0x0040)
        a.or_(A0, A0, T5)
        a.ori(T5, ZERO, 2)
        a.or_(T5, T5, T4)
        a.sll(A1, T5, 24)
        a.lui(T5, 0x0014)
        a.or_(A1, A1, T5)
        a.addiu(A2, S4, 32)
        a.ori(A3, ZERO, 13)
        a.ori(T5, ZERO, 1)
        a.sw(T5, 16, SP)
        a.jal("ohci_exec_td")
        a.nop
        a.bne(V0, ZERO, "msc_fail")
        a.nop

        # Check CSW bCSWStatus byte at +32 + 12 = +44 == 0
        a.lui(T2, 0xA000)
        a.or_(T2, S4, T2)
        a.lbu(V0, 44, T2)
        a.nop
        a.b("msc_ret")
        a.nop

        a.label("msc_fail")
        a.addiu(V0, ZERO, -1)

        a.label("msc_ret")
        a.lw(S4, 24, SP)
        a.lw(S3, 28, SP)
        a.lw(S2, 32, SP)
        a.lw(S1, 36, SP)
        a.lw(S0, 40, SP)
        a.lw(RA, 44, SP)
        a.nop
        a.jr(RA)
        a.addiu(SP, SP, 48)

        # =====================================================================
        # 7b. Helpers for SPU2 Hardware Stereo Ring Buffer (`CMD_SPU2_STEREO_RING`)
        # =====================================================================
        a.label("sring_ensure_spu")
        a.addiu(SP, SP, -24)
        a.sw(RA, 20, SP)
        a.la(T0, "bss_spu_inited")
        a.lw(T1, 0, T0)
        a.nop
        a.bne(T1, ZERO, "srens_done")
        a.nop
        a.ori(T1, ZERO, 1)
        a.sw(T1, 0, T0)
        a.ori(A0, ZERO, 1) # SD_INIT_HOT
        a.jal("sceSdInit")
        a.nop
        [0x0980, 0x0A80, 0x0F81, 0x1081, 0x0981, 0x0A81].each do |mreg|
          a.ori(A0, ZERO, mreg); a.ori(A1, ZERO, 0x3FFF); a.jal("sceSdSetParam"); a.nop
        end
        a.label("srens_done")
        a.lw(RA, 20, SP)
        a.nop
        a.jr(RA)
        a.addiu(SP, SP, 24)

        # sring_dma_sub(A0 = iop_src, A1 = spu_dst, A2 = byte_size)
        a.label("sring_dma_sub")
        a.addiu(SP, SP, -40)
        a.sw(RA, 36, SP)
        a.sw(S0, 32, SP)
        a.sw(S1, 28, SP)
        a.sw(S2, 24, SP)
        a.sw(S3, 20, SP)
        a.move(S0, A0)
        a.move(S1, A1)
        a.move(S2, A2)
        a.blez(S2, "srdma_ret")
        a.nop
        a.ori(S3, ZERO, 32)
        a.label("srdma_retry")
        a.ori(A0, ZERO, 1)
        a.move(A1, ZERO)
        a.move(A2, S0)
        a.move(A3, S1)
        a.sw(S2, 16, SP)
        a.jal("sceSdVoiceTrans")
        a.nop
        a.bgtz(V0, "srdma_wait")
        a.nop
        a.addiu(S3, S3, -1)
        a.blez(S3, "srdma_wait")
        a.nop
        a.ori(A0, ZERO, 250)
        a.jal("DelayThread")
        a.nop
        a.b("srdma_retry")
        a.nop
        a.label("srdma_wait")
        a.ori(A0, ZERO, 1)
        a.ori(A1, ZERO, 1)
        a.jal("sceSdVoiceTransStatus")
        a.nop
        a.ori(A0, ZERO, 220)
        a.jal("DelayThread")
        a.nop
        a.label("srdma_ret")
        a.lw(S3, 20, SP)
        a.lw(S2, 24, SP)
        a.lw(S1, 28, SP)
        a.lw(S0, 32, SP)
        a.lw(RA, 36, SP)
        a.nop
        a.jr(RA)
        a.addiu(SP, SP, 40)

        # sring_write_channel(A0 = iop_src_ptr, A1 = num_blocks, A2 = spu_ring_base, A3 = cur_wr_block)
        # Scrubs ADPCM loop flags (0x02), splits across 1,024-block (16 KB) ring wrap, maintains
        # block 0 = 0x06 (LOOP_START|REPEAT) and block 1023 = 0x03 (LOOP_END|REPEAT), and DMAs to SPU2.
        a.label("sring_write_channel")
        a.addiu(SP, SP, -48)
        a.sw(RA, 44, SP)
        a.sw(S0, 40, SP) # iop_src_ptr
        a.sw(S1, 36, SP) # num_blocks
        a.sw(S2, 32, SP) # spu_ring_base
        a.sw(S3, 28, SP) # cur_wr_block
        a.sw(S4, 24, SP) # part1_blks
        a.move(S0, A0)
        a.move(S1, A1)
        a.move(S2, A2)
        a.move(S3, A3)
        a.blez(S1, "srwc_ret")
        a.nop

        # Scrub byte +1 of every 16B block in [S0 .. S0 + S1*16) to 0x02 (LOOP_REPEAT)
        a.move(T0, S0)
        a.move(T1, S1)
        a.ori(T2, ZERO, 0x02)
        a.label("srwc_scrub")
        a.sb(T2, 1, T0)
        a.addiu(T0, T0, 16)
        a.addiu(T1, T1, -1)
        a.bgtz(T1, "srwc_scrub")
        a.nop

        # part1_blks = min(num_blocks, 1024 - cur_wr_block)
        a.ori(T0, ZERO, 1024)
        a.subu(T0, T0, S3) # rem_to_wrap
        a.move(S4, S1)
        a.sltu(T1, T0, S4)
        a.beq(T1, ZERO, "srwc_p1_flags")
        a.nop
        a.move(S4, T0)

        a.label("srwc_p1_flags")
        a.bne(S3, ZERO, "srwc_p1_chk_end")
        a.nop
        a.ori(T2, ZERO, 0x06)
        a.sb(T2, 1, S0) # block 0 of ring = LOOP_START | LOOP_REPEAT
        a.label("srwc_p1_chk_end")
        a.addu(T3, S3, S4)
        a.ori(T4, ZERO, 1024)
        a.bne(T3, T4, "srwc_p1_dma")
        a.nop
        a.addiu(T5, S4, -1)
        a.sll(T5, T5, 4)
        a.addu(T5, S0, T5)
        a.ori(T2, ZERO, 0x03)
        a.sb(T2, 1, T5) # block 1023 of ring = LOOP_END | LOOP_REPEAT

        a.label("srwc_p1_dma")
        a.jal("FlushDcache")
        a.nop
        a.move(A0, S0)
        a.sll(T0, S3, 4)
        a.addu(A1, S2, T0)
        a.sll(A2, S4, 4)
        a.jal("sring_dma_sub")
        a.nop

        # part2_blks = num_blocks - part1_blks
        a.subu(T0, S1, S4)
        a.blez(T0, "srwc_ret")
        a.nop
        a.sll(T1, S4, 4)
        a.addu(S0, S0, T1) # p2_src
        a.move(S4, T0)     # part2_blks
        a.ori(T2, ZERO, 0x06)
        a.sb(T2, 1, S0) # wrapped to block 0!
        a.ori(T4, ZERO, 1024)
        a.bne(S4, T4, "srwc_p2_dma")
        a.nop
        a.ori(T2, ZERO, 0x03)
        a.sb(T2, 0x3FF1, S0)
        a.label("srwc_p2_dma")
        a.jal("FlushDcache")
        a.nop
        a.move(A0, S0)
        a.move(A1, S2)
        a.sll(A2, S4, 4)
        a.jal("sring_dma_sub")
        a.nop

        a.label("srwc_ret")
        a.lw(S4, 24, SP)
        a.lw(S3, 28, SP)
        a.lw(S2, 32, SP)
        a.lw(S1, 36, SP)
        a.lw(S0, 40, SP)
        a.lw(RA, 44, SP)
        a.nop
        a.jr(RA)
        a.addiu(SP, SP, 48)

        # sring_koff_voices: silences & keys off Voices 22 & 23 cleanly
        a.label("sring_koff_voices")
        a.addiu(SP, SP, -24)
        a.sw(RA, 20, SP)
        [0x002C, 0x012C, 0x022C, 0x042C, 0x002E, 0x012E, 0x022E, 0x042E].each do |reg|
          a.ori(A0, ZERO, reg); a.move(A1, ZERO); a.jal("sceSdSetParam"); a.nop
        end
        a.ori(A0, ZERO, 0x1600) # SD_S_KOFF
        a.lui(A1, 0x00C0)       # Voices 22 & 23
        a.jal("sceSdSetSwitch")
        a.nop
        a.ori(A0, ZERO, 80)
        a.jal("DelayThread")
        a.nop
        a.ori(A0, ZERO, 0x1600)
        a.move(A1, ZERO)
        a.jal("sceSdSetSwitch")
        a.nop
        a.lw(RA, 20, SP)
        a.nop
        a.jr(RA)
        a.addiu(SP, SP, 24)

        # =====================================================================
        # 8. SIF RPC Dispatch Handler (`cio_rpc_dispatch`)
        #    A0 = fno, A1 = buf_ptr, A2 = size -> V0 = ret_buf_ptr
        # =====================================================================
        a.label("cio_rpc_dispatch")
        a.addiu(SP, SP, -64)
        a.sw(RA, 56, SP)
        a.sw(S0, 52, SP) # fno
        a.sw(S1, 48, SP) # buf_ptr
        a.sw(S2, 44, SP)
        a.sw(S3, 40, SP)
        a.sw(S4, 36, SP)
        a.sw(S5, 32, SP)
        a.sw(S6, 28, SP)
        a.sw(S7, 24, SP) # ret_buf_ptr (defaults to S1)

        a.move(S0, A0)
        a.move(S1, A1)
        a.move(S7, A1)

        # --- CMD 1: PROBE ---
        a.ori(T0, ZERO, CMD_PROBE)
        a.bne(S0, T0, "chk_cmd_ata_rd")
        a.nop

        a.jal("ohci_hw_init_and_enum")
        a.nop

        a.move(S2, ZERO) # flags
        a.sw(ZERO, 4, S1)
        a.sw(ZERO, 8, S1)
        a.sw(ZERO, 12, S1)
        a.sw(ZERO, 16, S1)
        a.sw(ZERO, 20, S1)
        a.sw(ZERO, 24, S1)

        # Probe DEV9 SPEED (0xB0000000 = KSEG1 of IOP DEV9 0x10000000)
        # Note: SPD_R_REV_1 (+0x00) is 0x0000 on PS2/PCSX2; SPD_R_REV_2 (+0x02) is 0x0011 and
        # SPD_R_REV_3 (+0x04) holds SPD_CAPS_SMAP (0x01) | SPD_CAPS_ATA (0x02) | SPD_CAPS_FLASH (0x20)!
        a.lui(S3, 0xB000)
        a.lhu(T0, 0x02, S3) # SPD_R_REV_2 (0x0011 when DEV9 SPEED ASIC is present)
        a.lhu(T1, 0x04, S3) # SPD_R_REV_3 (bit0=SMAP, bit1=ATA)
        a.nop
        a.or_(T0, T0, T1)
        a.beq(T0, ZERO, "probe_usb_fw")
        a.nop

        # Check ATA capability (SPD_CAPS_ATA = 0x02) -> issue IDENTIFY (0xEC)
        a.andi(T2, T1, 0x02)
        a.beq(T2, ZERO, "probe_smap")
        a.nop
        a.ori(T3, ZERO, 0xE0)
        a.sh(T3, 0x4C, S3)
        a.ori(T3, ZERO, 0xEC)
        a.sh(T3, 0x4E, S3)
        a.move(A0, S3)
        a.jal("ata_wait_ready")
        a.nop
        a.blez(V0, "probe_smap")
        a.nop
        a.andi(T3, V0, 0x08) # DRQ?
        a.beq(T3, ZERO, "probe_smap")
        a.nop
        # Read 256 halfwords of IDENTIFY; words 60..61 hold total LBA28 sectors!
        a.move(T4, ZERO)
        a.move(T5, ZERO)
        a.label("ata_ident_loop")
        a.lhu(T6, 0x40, S3)
        a.nop
        a.ori(T7, ZERO, 60)
        a.bne(T4, T7, "ata_ident_chk61")
        a.nop
        a.move(T5, T6)
        a.label("ata_ident_chk61")
        a.ori(T7, ZERO, 61)
        a.bne(T4, T7, "ata_ident_next")
        a.nop
        a.sll(T6, T6, 16)
        a.or_(T5, T5, T6)
        a.label("ata_ident_next")
        a.addiu(T4, T4, 1)
        a.sltiu(T7, T4, 256)
        a.bne(T7, ZERO, "ata_ident_loop")
        a.nop
        a.blez(T5, "probe_smap")
        a.nop
        a.ori(S2, S2, 0x01) # hdd_present!
        a.sw(T5, 4, S1)     # hdd_total_sectors

        a.label("probe_smap")
        a.lhu(T1, 0x04, S3)
        a.nop
        a.andi(T2, T1, 0x01) # SPD_CAPS_SMAP = 0x01!
        a.beq(T2, ZERO, "probe_usb_fw")
        a.nop
        a.ori(S2, S2, 0x02) # net_present!
        a.jal("smap_hw_init")
        a.nop
        # Read EMAC3 ADDR_HI (0x201C) & ADDR_LO (0x2020) or default PS2 MAC 00:04:1F:xx:xx:xx
        a.lui(S3, 0xB000)
        a.lhu(T3, 0x201E, S3) # EMAC3 ADDR_HI lo16 (bytes 0..1)
        a.lhu(T4, 0x2020, S3) # EMAC3 ADDR_LO hi16 (bytes 2..3)
        a.lhu(T5, 0x2022, S3) # EMAC3 ADDR_LO lo16 (bytes 4..5)
        a.nop
        a.or_(T6, T3, T4)
        a.or_(T6, T6, T5)
        a.bne(T6, ZERO, "probe_store_mac")
        a.nop
        # Synthesize valid Sony PS2 OUI 00:04:1F:C1:72:01 if EMAC3 ADDR was unseeded
        a.li(T3, 0x0004)
        a.li(T4, 0x1FC1)
        a.li(T5, 0x7201)
        a.sh(ZERO, 0x201C, S3)
        a.sh(T3, 0x201E, S3)
        a.sh(T4, 0x2020, S3)
        a.sh(T5, 0x2022, S3)
        a.label("probe_store_mac")
        a.srl(T7, T3, 8); a.sb(T7, 8, S1); a.sb(T3, 9, S1)
        a.srl(T7, T4, 8); a.sb(T7, 10, S1); a.sb(T4, 11, S1)
        a.srl(T7, T5, 8); a.sb(T7, 12, S1); a.sb(T5, 13, S1)

        a.label("probe_usb_fw")
        # OHCI revision
        a.lui(T0, 0xBF80)
        a.ori(T0, T0, 0x1600)
        a.lw(T1, 0x00, T0)
        a.nop
        a.andi(T1, T1, 0xFF)
        a.sw(T1, 16, S1)
        a.ori(T2, ZERO, 0x10)
        a.bne(T1, T2, "probe_fw")
        a.nop
        a.ori(S2, S2, 0x04) # usb_ohci_ok

        a.la(T0, "bss_usb_kbd_addr"); a.lw(T1, 0, T0); a.nop
        a.blez(T1, "probe_chk_ms"); a.nop; a.ori(S2, S2, 0x08)
        a.label("probe_chk_ms")
        a.la(T0, "bss_usb_mouse_addr"); a.lw(T1, 0, T0); a.nop
        a.blez(T1, "probe_chk_msc"); a.nop; a.ori(S2, S2, 0x10)
        a.label("probe_chk_msc")
        a.la(T0, "bss_usb_msc_addr"); a.lw(T1, 0, T0); a.lw(T2, 12, T0); a.nop
        a.blez(T1, "probe_fw"); a.nop
        a.ori(S2, S2, 0x20)
        a.sw(T2, 20, S1)

        a.label("probe_fw")
        # FireWire / i.LINK CXD3222 Version register at 0xBF808400
        a.lui(T0, 0xBF80)
        a.ori(T0, T0, 0x8400)
        a.lw(T1, 0x00, T0)
        a.nop
        a.sw(T1, 24, S1)
        a.beq(T1, ZERO, "probe_done")
        a.nop
        a.addiu(T2, ZERO, -1)
        a.beq(T1, T2, "probe_done")
        a.nop
        a.ori(S2, S2, 0x40)

        a.label("probe_done")
        a.sw(S2, 0, S1)
        a.b("cio_rpc_done")
        a.nop

        # --- CMD 2 & 3: ATA DMA8 READ (0xC8) / WRITE (0xCA) SECTORS ---
        a.label("chk_cmd_ata_rd")
        a.ori(T0, ZERO, CMD_ATA_READ)
        a.beq(S0, T0, "do_ata_dma_io")
        a.nop
        a.ori(T0, ZERO, CMD_ATA_WRITE)
        a.bne(S0, T0, "chk_cmd_usb_hid")
        a.nop

        a.label("do_ata_dma_io")
        a.lw(S2, 0, S1) # lba
        a.lw(S3, 4, S1) # count (1..8)
        a.jal("FlushDcache")
        a.nop

        # Enable IOP DMA Channel 8 (DEV9) in DPCR2 (0xBF801570 |= 0x80; Ch7=bit3, Ch8=bit7!)
        a.lui(T0, 0xBF80)
        a.lw(T1, 0x1570, T0)
        a.nop
        a.ori(T1, T1, 0x80)
        a.sw(T1, 0x1570, T0)

        a.lui(A0, 0xB000)
        a.jal("ata_wait_ready")
        a.nop
        a.blez(V0, "ata_io_err")
        a.nop

        a.lui(T0, 0xB000)
        a.ori(T1, ZERO, 0x06)
        a.sh(T1, 0x24, T0)   # SPD_R_DMA_CTRL = 0x06 (ATA DMA, bit 0 = 0)
        a.sh(ZERO, 0x32, T0) # SPD_R_XFR_CTRL = 0
        a.ori(T1, ZERO, 0x03)
        a.sh(T1, 0x38, T0)    # SPD_R_DBUF_STAT = 0x03 (reset SPEED 8KB FIFO)
        a.lhu(ZERO, 0x4E, T0) # clear any prior ATA interrupt

        # Program LBA28 taskfile (ATA_R_SELECT 0x4C with LBA bit 0x40 FIRST!)
        a.srl(T1, S2, 24); a.andi(T1, T1, 0x0F); a.ori(T1, T1, 0xE0); a.sh(T1, 0x4C, T0)
        a.sh(S3, 0x44, T0) # nsector
        a.andi(T1, S2, 0xFF); a.sh(T1, 0x46, T0)
        a.srl(T1, S2, 8); a.andi(T1, T1, 0xFF); a.sh(T1, 0x48, T0)
        a.srl(T1, S2, 16); a.andi(T1, T1, 0xFF); a.sh(T1, 0x4A, T0)

        # Configure SPD_R_IF_CTRL (+0x64) & issue ATA DMA command (+0x4E) & SPD_R_XFR_CTRL (+0x32)
        a.lui(T4, 0xBF80)
        a.addiu(T5, S1, 0x40)
        a.li(T6, 0x1FFFFFFF)
        a.and_(T5, T5, T6)
        a.sw(T5, 0x1510, T4) # D8_MADR
        a.sll(T6, S3, 18)
        a.ori(T6, T6, 32)
        a.sw(T6, 0x1514, T4) # D8_BCR = ((count * 4) << 16) | 32 words

        a.ori(T2, ZERO, CMD_ATA_READ)
        a.beq(S0, T2, "ata_dma8_dir_rd")
        a.nop
        # WRITE DMA: SPD_R_IF_CTRL = 0x44 (no reset + ATA_DMAEN), CMD = 0xCA, XFR_CTRL = 0x83, D8_CHCR = 0x01000201
        a.ori(T1, ZERO, 0x44)
        a.sh(T1, 0x64, T0)
        a.ori(T1, ZERO, 0xCA)
        a.sh(T1, 0x4E, T0)
        a.ori(T1, ZERO, 0x83)
        a.sh(T1, 0x32, T0)
        a.li(T7, 0x01000201_u32)
        a.b("ata_dma8_start")
        a.nop

        a.label("ata_dma8_dir_rd")
        # READ DMA: SPD_R_IF_CTRL = 0x46 (no reset + ATA_DMAEN + SPD_IF_READ), CMD = 0xC8, XFR_CTRL = 0x82, D8_CHCR = 0x01000200
        a.ori(T1, ZERO, 0x46)
        a.sh(T1, 0x64, T0)
        a.ori(T1, ZERO, 0xC8)
        a.sh(T1, 0x4E, T0)
        a.ori(T1, ZERO, 0x82)
        a.sh(T1, 0x32, T0)
        a.li(T7, 0x01000200_u32)

        a.label("ata_dma8_start")
        a.sw(T7, 0x1518, T4) # D8_CHCR start!

        # Wait for DMA8 CHCR bit 24 (0x01000000) to clear
        a.li(T6, 2_000_000)
        a.label("ata_wait_dma8_chcr")
        a.lw(T7, 0x1518, T4)
        a.nop
        a.lui(T8, 0x0100)
        a.and_(T7, T7, T8)
        a.beq(T7, ZERO, "ata_dma8_done")
        a.nop
        a.addiu(T6, T6, -1)
        a.bgtz(T6, "ata_wait_dma8_chcr")
        a.nop
        a.b("ata_io_err")
        a.nop

        a.label("ata_dma8_done")
        a.sh(ZERO, 0x32, T0) # SPD_R_XFR_CTRL = 0
        a.ori(T1, ZERO, 0x40)
        a.sh(T1, 0x64, T0) # SPD_R_IF_CTRL = 0x40 (DMA off, keep ATA out of reset)
        a.move(A0, T0)
        a.jal("ata_wait_ready")
        a.nop
        a.blez(V0, "ata_io_err")
        a.nop
        a.lui(T0, 0xB000)
        a.lhu(T1, 0x4E, T0) # acknowledge ATA interrupt & check ERR
        a.nop
        a.andi(T1, T1, 0x01)
        a.bne(T1, ZERO, "ata_io_err")
        a.nop

        a.ori(T2, ZERO, CMD_ATA_WRITE)
        a.bne(S0, T2, "ata_io_finish")
        a.nop
        a.ori(T1, ZERO, 0xE7) # FLUSH CACHE after write
        a.sh(T1, 0x4E, T0)
        a.move(A0, T0)
        a.jal("ata_wait_ready")
        a.nop

        a.label("ata_io_finish")
        a.jal("FlushDcache")
        a.nop

        a.label("ata_io_ok")
        a.sw(ZERO, 0, S1)
        a.b("cio_rpc_done")
        a.nop

        a.label("ata_io_err")
        a.addiu(T0, ZERO, -1)
        a.sw(T0, 0, S1)
        a.b("cio_rpc_done")
        a.nop

        # --- CMD 4: USB POLL HID (Keyboard + Mouse) ---
        a.label("chk_cmd_usb_hid")
        a.ori(T0, ZERO, CMD_USB_POLL_HID)
        a.bne(S0, T0, "chk_cmd_msc_rd")
        a.nop
        a.jal("ohci_hw_init_and_enum")
        a.nop
        a.sw(ZERO, 0, S1)
        a.sw(ZERO, 4, S1)
        a.sw(ZERO, 8, S1)
        a.sw(ZERO, 12, S1)
        a.sw(ZERO, 16, S1)

        # Poll Keyboard if attached
        a.la(T0, "bss_usb_kbd_addr")
        a.lw(T1, 0, T0)
        a.lw(T2, 4, T0)
        a.lw(T3, 8, T0) # toggle
        a.nop
        a.blez(T1, "poll_hid_mouse")
        a.nop
        a.sll(T2, T2, 7)
        a.or_(A0, T1, T2)
        a.lui(T4, 0x0008) # mps = 8
        a.or_(A0, A0, T4)
        a.ori(T4, ZERO, 2)
        a.or_(T4, T4, T3)
        a.sll(A1, T4, 24)
        a.lui(T4, 0x0014) # IN | rounding
        a.or_(A1, A1, T4)
        a.la(T5, "bss_usb_scratch")
        a.li(T6, 0x1FFFFFFF)
        a.and_(A2, T5, T6)
        a.ori(A3, ZERO, 8)
        a.sw(ZERO, 16, SP)
        a.jal("ohci_exec_td")
        a.nop
        a.bne(V0, ZERO, "poll_hid_mouse")
        a.nop
        a.la(T0, "bss_usb_kbd_addr")
        a.lw(T3, 8, T0); a.nop; a.ori(T4, ZERO, 1); a.subu(T3, T4, T3); a.sw(T3, 8, T0)
        a.la(T5, "bss_usb_scratch"); a.lui(T6, 0xA000); a.or_(T5, T5, T6)
        a.lw(T7, 0, T5); a.lw(T8, 4, T5); a.nop
        a.ori(T9, ZERO, 1); a.sw(T9, 0, S1)
        a.sw(T7, 4, S1); a.sw(T8, 8, S1)

        a.label("poll_hid_mouse")
        a.la(T0, "bss_usb_mouse_addr")
        a.lw(T1, 0, T0)
        a.lw(T2, 4, T0)
        a.lw(T3, 8, T0)
        a.nop
        a.blez(T1, "cio_rpc_done")
        a.nop
        a.sll(T2, T2, 7)
        a.or_(A0, T1, T2)
        a.lui(T4, 0x0008)
        a.or_(A0, A0, T4)
        a.ori(T4, ZERO, 2)
        a.or_(T4, T4, T3)
        a.sll(A1, T4, 24)
        a.lui(T4, 0x0014)
        a.or_(A1, A1, T4)
        a.la(T5, "bss_usb_scratch")
        a.li(T6, 0x1FFFFFFF)
        a.and_(A2, T5, T6)
        a.addiu(A2, A2, 16)
        a.ori(A3, ZERO, 4)
        a.sw(ZERO, 16, SP)
        a.jal("ohci_exec_td")
        a.nop
        a.bne(V0, ZERO, "cio_rpc_done")
        a.nop
        a.la(T0, "bss_usb_mouse_addr")
        a.lw(T3, 8, T0); a.nop; a.ori(T4, ZERO, 1); a.subu(T3, T4, T3); a.sw(T3, 8, T0)
        a.la(T5, "bss_usb_scratch"); a.lui(T6, 0xA000); a.or_(T5, T5, T6)
        a.lw(T7, 16, T5); a.nop
        a.lw(T8, 0, S1); a.nop; a.ori(T8, T8, 2); a.sw(T8, 0, S1)
        a.sw(T7, 12, S1)
        a.b("cio_rpc_done")
        a.nop

        # --- CMD 5 & 6: USB MASS STORAGE READ / WRITE SECTORS ---
        a.label("chk_cmd_msc_rd")
        a.ori(T0, ZERO, CMD_USB_MSC_READ)
        a.beq(S0, T0, "do_msc_io")
        a.nop
        a.ori(T0, ZERO, CMD_USB_MSC_WRITE)
        a.bne(S0, T0, "chk_cmd_net_tx")
        a.nop

        a.label("do_msc_io")
        a.jal("ohci_hw_init_and_enum")
        a.nop
        # Flush D-Cache so OHCI DMA sees rpc_buf writes!
        a.jal("FlushDcache")
        a.nop
        a.ori(T0, ZERO, CMD_USB_MSC_READ)
        a.beq(S0, T0, "msc_op_rd")
        a.nop
        a.ori(A0, ZERO, 0x2A) # WRITE_10
        a.b("msc_op_call")
        a.nop
        a.label("msc_op_rd")
        a.ori(A0, ZERO, 0x28) # READ_10
        a.label("msc_op_call")
        a.lw(A1, 0, S1) # lba
        a.lw(A2, 4, S1) # count
        a.li(T1, 0x1FFFFFFF)
        a.addiu(A3, S1, 0x40)
        a.and_(A3, A3, T1)
        a.jal("ohci_msc_cmd")
        a.nop
        a.sw(V0, 0, S1)
        a.jal("FlushDcache")
        a.nop
        a.b("cio_rpc_done")
        a.nop

        # --- CMD 7: SMAP NET TX RAW ETHERNET FRAME ---
        a.label("chk_cmd_net_tx")
        a.ori(T0, ZERO, CMD_NET_TX_RAW)
        a.bne(S0, T0, "chk_cmd_net_rx")
        a.nop
        a.jal("smap_hw_init")
        a.nop
        a.lw(S2, 0, S1) # frame_len
        a.nop
        a.blez(S2, "net_tx_zero")
        a.nop

        a.lui(T0, 0xB000)
        # Track 16KB TX FIFO write pointer in exact lockstep (+4 & 0x3FFF per 32-bit word written to 0x1100)
        a.la(T8, "bss_tx_fifo_ptr")
        a.lw(S3, 0, T8)
        a.nop
        a.move(T1, S3)

        # Push (frame_len + 3) >> 2 32-bit words into SMAP_R_TXFIFO_DATA (0x1100)
        a.addiu(T2, S2, 3)
        a.srl(T2, T2, 2)
        a.addiu(T3, S1, 0x40)
        a.label("net_tx_fifo_loop")
        a.blez(T2, "net_tx_fifo_done")
        a.nop
        a.lw(T4, 0, T3)
        a.nop
        a.sw(T4, 0x1100, T0)
        a.addiu(T1, T1, 4)
        a.andi(T1, T1, 0x3FFF)
        a.addiu(T3, T3, 4)
        a.addiu(T2, T2, -1)
        a.b("net_tx_fifo_loop")
        a.nop

        a.label("net_tx_fifo_done")
        a.la(T8, "bss_tx_fifo_ptr")
        a.sw(T1, 0, T8)
        # Advance TX BD ring index (0..63) at 0x3000 + idx * 8; pointer = S3 + 0x1000
        a.la(T8, "bss_tx_bd_idx")
        a.lw(T7, 0, T8)
        a.nop
        a.andi(T7, T7, 63)
        a.addiu(T9, T7, 1)
        a.andi(T9, T9, 63)
        a.sw(T9, 0, T8)
        a.sll(T7, T7, 3)
        a.ori(T8, T0, 0x3000)
        a.addu(T8, T8, T7) # T8 = &TX_BD[idx]

        a.addiu(T4, S3, 0x1000)
        a.sh(T4, 6, T8) # pointer = wr_ptr + 0x1000
        a.sh(S2, 4, T8) # length = S2
        a.li(T4, 0x8300)
        a.sh(T4, 0, T8) # ctrl = READY(0x8000) | GEN_FCS(0x0200) | GEN_PAD(0x0100)
        a.ori(T4, ZERO, 1)
        a.sb(T4, 0x1010, T0) # SMAP_R_TXFIFO_FRAME_INC (0x1010)
        # Kick EMAC3 TxMODE0 (0x2008): GNP_0 = 0x80000000 -> hi16 = 0x8000
        a.li(T4, 0x8000)
        a.sh(T4, 0x2008, T0)
        a.sh(ZERO, 0x200A, T0)

        # Wait briefly for TX BD[idx] READY bit (0x8000) to clear
        a.li(T5, 50_000)
        a.label("net_tx_wait")
        a.lhu(T6, 0, T8)
        a.nop
        a.andi(T6, T6, 0x8000)
        a.beq(T6, ZERO, "net_tx_ok")
        a.nop
        a.addiu(T5, T5, -1)
        a.bgtz(T5, "net_tx_wait")
        a.nop

        a.label("net_tx_ok")
        a.sw(S2, 0, S1)
        a.b("cio_rpc_done")
        a.nop
        a.label("net_tx_zero")
        a.sw(ZERO, 0, S1)
        a.b("cio_rpc_done")
        a.nop

        # --- CMD 8: SMAP NET RX RAW ETHERNET FRAME ---
        a.label("chk_cmd_net_rx")
        a.ori(T0, ZERO, CMD_NET_RX_RAW)
        a.bne(S0, T0, "chk_cmd_cdvd_rd")
        a.nop
        a.jal("smap_hw_init")
        a.nop
        a.sw(ZERO, 0, S1)
        a.lui(T0, 0xB000)
        a.lbu(T1, 0x103C, T0) # RXFIFO_FRAME_CNT
        a.nop
        a.blez(T1, "cio_rpc_done")
        a.nop

        # Scan 64 RX BDs (0x3200..0x33FF) for first BD with EMPTY (0x8000) == 0
        a.la(T8, "bss_rx_bd_idx")
        a.lw(T2, 0, T8)
        a.nop
        a.ori(T3, ZERO, 64)
        a.label("net_rx_scan")
        a.blez(T3, "cio_rpc_done")
        a.nop
        a.andi(T2, T2, 63)
        a.sll(T4, T2, 3)
        a.ori(T5, T0, 0x3200)
        a.addu(T5, T5, T4)
        a.lhu(T6, 0, T5) # ctrl_stat
        a.nop
        a.andi(T7, T6, 0x8000)
        a.beq(T7, ZERO, "net_rx_found")
        a.nop
        a.addiu(T2, T2, 1)
        a.addiu(T3, T3, -1)
        a.b("net_rx_scan")
        a.nop

        a.label("net_rx_found")
        a.lhu(S2, 4, T5) # pkt_len
        a.lhu(T6, 6, T5) # rx_fifo_ptr
        a.nop
        a.sh(T6, 0x1034, T0) # RXFIFO_RD_PTR = rx_fifo_ptr
        # Clamp pkt_len <= 1536
        a.sltiu(T7, S2, 1537)
        a.bne(T7, ZERO, "net_rx_len_ok")
        a.nop
        a.ori(S2, ZERO, 1536)
        a.label("net_rx_len_ok")
        a.addiu(T4, S2, 3)
        a.srl(T4, T4, 2)
        a.addiu(T7, S1, 0x40)
        a.label("net_rx_fifo_loop")
        a.blez(T4, "net_rx_fifo_done")
        a.nop
        a.lw(T9, 0x1200, T0) # RXFIFO_DATA
        a.nop
        a.sw(T9, 0, T7)
        a.addiu(T7, T7, 4)
        a.addiu(T4, T4, -1)
        a.b("net_rx_fifo_loop")
        a.nop

        a.label("net_rx_fifo_done")
        # Mark BD EMPTY again, advance rx_bd_idx, decrement RXFIFO_FRAME_DEC
        a.li(T9, 0x8000)
        a.sh(T9, 0, T5)
        a.addiu(T2, T2, 1)
        a.andi(T2, T2, 63)
        a.sw(T2, 0, T8)
        a.ori(T9, ZERO, 1)
        a.sb(T9, 0x1040, T0) # RXFIFO_FRAME_DEC
        a.sw(S2, 0, S1)
        a.b("cio_rpc_done")
        a.nop

        # --- CMD 9: DIRECT CDVD 2048B SECTOR READ (0(S1)=lba, 4(S1)=count 1..2 -> 0x40(S1)) ---
        a.label("chk_cmd_cdvd_rd")
        a.ori(T0, ZERO, CMD_CDVD_READ)
        a.bne(S0, T0, "chk_cmd_spu_up")
        a.nop
        a.lw(S2, 0, S1) # lba
        a.lw(S3, 4, S1) # count
        a.nop
        a.blez(S3, "cdvd_rd_fail")
        a.nop
        a.sltiu(T0, S3, 3)
        a.bne(T0, ZERO, "cdvd_cnt_ok")
        a.nop
        a.ori(S3, ZERO, 2)
        a.label("cdvd_cnt_ok")
        # Cooperatively poll non-blocking `sceCdSync(1)` (never blocking on `rom0:CDVDMAN`'s single-waiter
        # event flag concurrently with `S.IRX`) before and after `sceCdRead`!
        a.ori(S4, ZERO, 256)
        a.label("cdvd_rd_retry")
        a.ori(A0, ZERO, 1)
        a.jal("sceCdSync")
        a.nop
        a.bne(V0, ZERO, "cdvd_rd_busy_yield")
        a.nop
        a.la(A3, "bss_usb_scratch")
        a.ori(T0, ZERO, 5)
        a.sw(T0, 0, A3)
        a.move(A0, S2)
        a.move(A1, S3)
        a.addiu(A2, S1, 0x40)
        a.jal("sceCdRead")
        a.nop
        a.bgtz(V0, "cdvd_rd_sync")
        a.nop
        a.label("cdvd_rd_busy_yield")
        a.addiu(S4, S4, -1)
        a.blez(S4, "cdvd_rd_fail")
        a.nop
        a.ori(A0, ZERO, 2000) # 2,000 us = 2 ms cooperative yield to S.IRX thread
        a.jal("DelayThread")
        a.nop
        a.b("cdvd_rd_retry")
        a.nop
        a.label("cdvd_rd_sync")
        a.ori(S4, ZERO, 4000)
        a.label("cdvd_rd_post_poll")
        a.ori(A0, ZERO, 1)
        a.jal("sceCdSync")
        a.nop
        a.beq(V0, ZERO, "cdvd_rd_post_done")
        a.nop
        a.addiu(S4, S4, -1)
        a.blez(S4, "cdvd_rd_post_done")
        a.nop
        a.ori(A0, ZERO, 500) # 500 us cooperative poll
        a.jal("DelayThread")
        a.nop
        a.b("cdvd_rd_post_poll")
        a.nop
        a.label("cdvd_rd_post_done")
        a.jal("FlushDcache")
        a.nop
        a.sw(ZERO, 0, S1) # status = 0 (OK)
        a.sll(T0, S3, 11) # count * 2048
        a.sw(T0, 4, S1)
        a.b("cio_rpc_done")
        a.nop
        a.label("cdvd_rd_fail")
        a.addiu(T0, ZERO, -1)
        a.sw(T0, 0, S1)
        a.sw(ZERO, 4, S1)
        a.b("cio_rpc_done")
        a.nop

        # --- CMD 10: SPU2 SOUND RAM UPLOAD (0(S1)=spu_addr, 4(S1)=byte_len <= 4096, 0x40(S1)=adpcm) ---
        a.label("chk_cmd_spu_up")
        a.ori(T0, ZERO, CMD_SPU2_UPLOAD)
        a.bne(S0, T0, "chk_cmd_spu_vc")
        a.nop
        a.la(T0, "bss_spu_inited")
        a.lw(T1, 0, T0)
        a.nop
        a.bne(T1, ZERO, "spu_up_inited")
        a.nop
        a.ori(T1, ZERO, 1)
        a.sw(T1, 0, T0)
        a.ori(A0, ZERO, 1) # SD_INIT_HOT (preserves active Voice 0 stream if running!)
        a.jal("sceSdInit")
        a.nop
        [0x0980, 0x0A80, 0x0F81, 0x1081, 0x0981, 0x0A81].each do |mreg|
          a.ori(A0, ZERO, mreg); a.ori(A1, ZERO, 0x3FFF); a.jal("sceSdSetParam"); a.nop
        end
        a.label("spu_up_inited")
        a.jal("FlushDcache")
        a.nop
        a.lw(S2, 0, S1) # spu_addr
        a.lw(S3, 4, S1) # byte_size (64B aligned, <= 4096)
        a.nop
        a.sltiu(T0, S3, 4097)
        a.bne(T0, ZERO, "spu_up_sz_ok")
        a.nop
        a.ori(S3, ZERO, 4096)
        a.label("spu_up_sz_ok")
        # sceSdVoiceTrans(1, 0, S1 + 0x40, spu_addr, byte_size) — retry with 300 us yield if SPU2 FIFO is still draining (V0 < 0)!
        a.ori(S4, ZERO, 32)
        a.label("spu_up_vt_retry")
        a.ori(A0, ZERO, 1) # DMA channel 1 (avoids colliding with S.IRX stream channel 0!)
        a.move(A1, ZERO)   # SD_TRANS_MODE_WRITE | SD_TRANS_BY_DMA
        a.addiu(A2, S1, 0x40)
        a.move(A3, S2)
        a.sw(S3, 16, SP)
        a.jal("sceSdVoiceTrans")
        a.nop
        a.bgtz(V0, "spu_up_vt_ok")
        a.nop
        a.addiu(S4, S4, -1)
        a.blez(S4, "spu_up_vt_ok")
        a.nop
        a.ori(A0, ZERO, 300)
        a.jal("DelayThread")
        a.nop
        a.b("spu_up_vt_retry")
        a.nop
        a.label("spu_up_vt_ok")
        a.ori(A0, ZERO, 1)
        a.ori(A1, ZERO, 1) # SD_TRANS_STATUS_WAIT
        a.jal("sceSdVoiceTransStatus")
        a.nop
        a.ori(S4, ZERO, 32)
        a.label("spu_up_post_wait")
        a.ori(A0, ZERO, 1)
        a.move(A1, ZERO) # SD_TRANS_STATUS_CHECK
        a.jal("sceSdVoiceTransStatus")
        a.nop
        a.bgtz(V0, "spu_up_post_drain")
        a.nop
        a.addiu(S4, S4, -1)
        a.blez(S4, "spu_up_post_drain")
        a.nop
        a.ori(A0, ZERO, 300)
        a.jal("DelayThread")
        a.nop
        a.b("spu_up_post_wait")
        a.nop
        a.label("spu_up_post_drain")
        a.ori(A0, ZERO, 1500) # 1.5 ms SPU2 Core 1 internal FIFO drain for 4 KB chunks
        a.jal("DelayThread")
        a.nop
        a.sw(ZERO, 0, S1)
        a.b("cio_rpc_done")
        a.nop

        # --- CMD 11: SPU2 VOICE PLAY/STOP/VOL/PITCH/PAUSE_ALL/RESUME_ALL/STOP_ALL/QUERY_NAX ---
        # Layout: 0:voice(0..23), 4:act(0=stop,1=play,2=vol,3=pitch,5=pause_all,6=resume_all,7=stop_all,8=query_nax),
        #         8:ssa, 12:lsa, 16:pitch(or has_scale for act=6), 20:voll(or scale_256 for act=6), 24:volr
        a.label("chk_cmd_spu_vc")
        a.ori(T0, ZERO, CMD_SPU2_VOICE)
        a.bne(S0, T0, "chk_cmd_rtc")
        a.nop
        a.la(T0, "bss_spu_inited")
        a.lw(T1, 0, T0)
        a.nop
        a.bne(T1, ZERO, "spu_vc_inited")
        a.nop
        a.ori(T1, ZERO, 1)
        a.sw(T1, 0, T0)
        a.ori(A0, ZERO, 1)
        a.jal("sceSdInit")
        a.nop
        [0x0980, 0x0A80, 0x0F81, 0x1081, 0x0981, 0x0A81].each do |mreg|
          a.ori(A0, ZERO, mreg); a.ori(A1, ZERO, 0x3FFF); a.jal("sceSdSetParam"); a.nop
        end
        a.label("spu_vc_inited")
        a.lw(S2, 0, S1) # voice (0..23)
        a.lw(S3, 4, S1) # action
        a.nop
        a.andi(S2, S2, 31)

        # action == 8: QUERY_VOICE_NAX -> returns sceSdGetAddr(0x2240 | (voice << 1)) in 0(S1)
        a.ori(T0, ZERO, 8)
        a.bne(S3, T0, "spu_vc_chk_act5")
        a.nop
        a.sll(T1, S2, 1)
        a.ori(A0, T1, 0x2240)
        a.jal("sceSdGetAddr")
        a.nop
        a.sw(V0, 0, S1)
        a.jal("FlushDcache")
        a.nop
        a.b("cio_rpc_done")
        a.nop

        # action == 5: PAUSE_ALL_SFX (freeze active polyphonic Voices 2..21 in-place via PITCH=0, VOLL=0, VOLR=0)
        a.label("spu_vc_chk_act5")
        a.ori(T0, ZERO, 5)
        a.bne(S3, T0, "spu_vc_chk_act6")
        a.nop
        a.la(T0, "bss_sfx_paused")
        a.ori(T1, ZERO, 1)
        a.sw(T1, 0, T0)
        a.ori(A0, ZERO, 0x1700) # SD_S_ENDX Core 0 (hardware end-block latch bitmask)
        a.jal("sceSdGetSwitch")
        a.nop
        a.move(S5, V0) # endx bitmask
        a.la(S4, "bss_voice_state")
        a.addiu(S4, S4, 16) # &bss_voice_state[2]
        a.ori(S2, ZERO, 2)  # voice = 2..21
        a.ori(S6, ZERO, 4)  # bitmask = (1 << 2)
        a.label("spu_vc_pause_loop")
        a.sltiu(T0, S2, 22)
        a.beq(T0, ZERO, "spu_vc_done")
        a.nop
        a.lhu(T1, 6, S4) # flags (bit 0 = active, bit 1 = paused, bit 2 = loop)
        a.nop
        a.andi(T2, T1, 1)
        a.beq(T2, ZERO, "spu_vc_pause_next")
        a.nop
        # If one-shot ((flags & 4) == 0) AND hardware ENDX bit is set, voice already finished naturally -> clear state!
        a.andi(T2, T1, 4)
        a.bne(T2, ZERO, "spu_vc_pause_do")
        a.nop
        a.and_(T3, S5, S6)
        a.beq(T3, ZERO, "spu_vc_pause_do")
        a.nop
        a.sw(ZERO, 0, S4)
        a.sw(ZERO, 4, S4)
        a.b("spu_vc_pause_next")
        a.nop
        a.label("spu_vc_pause_do")
        a.ori(T1, T1, 2) # mark paused bit
        a.sh(T1, 6, S4)
        a.sll(S3, S2, 1)
        a.ori(A0, S3, 0x0200) # PITCH = 0 first so ADPCM decoder halts on exact sample nibble!
        a.move(A1, ZERO)
        a.jal("sceSdSetParam")
        a.nop
        a.move(A0, S3) # VOLL = 0
        a.move(A1, ZERO)
        a.jal("sceSdSetParam")
        a.nop
        a.ori(A0, S3, 0x0100) # VOLR = 0
        a.move(A1, ZERO)
        a.jal("sceSdSetParam")
        a.nop
        a.label("spu_vc_pause_next")
        a.addiu(S4, S4, 8)
        a.sll(S6, S6, 1)
        a.addiu(S2, S2, 1)
        a.b("spu_vc_pause_loop")
        a.nop

        # action == 6: RESUME_ALL_SFX (unfreeze paused Voices 2..21, optionally rescaling volume if 16(S1) != 0)
        a.label("spu_vc_chk_act6")
        a.ori(T0, ZERO, 6)
        a.bne(S3, T0, "spu_vc_chk_act7")
        a.nop
        a.la(T0, "bss_sfx_paused")
        a.sw(ZERO, 0, T0)
        a.lw(S5, 16, S1) # has_scale (0 = 1.0x, non-zero = use 20(S1) / 256)
        a.lw(S6, 20, S1) # scale_256
        a.nop
        a.bne(S5, ZERO, "spu_vc_res_sc_ok")
        a.nop
        a.ori(S6, ZERO, 256)
        a.label("spu_vc_res_sc_ok")
        a.bgez(S6, "spu_vc_res_sc_pos")
        a.nop
        a.move(S6, ZERO)
        a.label("spu_vc_res_sc_pos")
        a.la(S4, "bss_voice_state")
        a.addiu(S4, S4, 16) # &bss_voice_state[2]
        a.ori(S2, ZERO, 2)  # voice = 2..21
        a.label("spu_vc_res_loop")
        a.sltiu(T0, S2, 22)
        a.beq(T0, ZERO, "spu_vc_done")
        a.nop
        a.lhu(T1, 6, S4) # flags
        a.nop
        a.andi(T2, T1, 3)
        a.ori(T3, ZERO, 3) # must be active (1) AND paused (2)
        a.bne(T2, T3, "spu_vc_res_next")
        a.nop
        a.andi(T1, T1, 0xFFFD) # clear bit 1 (paused)
        a.sh(T1, 6, S4)
        a.lhu(T4, 2, S4) # saved_voll
        a.lhu(T5, 4, S4) # saved_volr
        a.nop
        a.ori(T0, ZERO, 256)
        a.beq(S6, T0, "spu_vc_res_vol_rdy")
        a.nop
        a.multu(T4, S6); a.mflo(T4); a.srl(T4, T4, 8)
        a.sltiu(T6, T4, 0x4000); a.bne(T6, ZERO, "spu_vc_rvl_ok"); a.nop; a.ori(T4, ZERO, 0x3FFF); a.label("spu_vc_rvl_ok")
        a.multu(T5, S6); a.mflo(T5); a.srl(T5, T5, 8)
        a.sltiu(T6, T5, 0x4000); a.bne(T6, ZERO, "spu_vc_rvr_ok"); a.nop; a.ori(T5, ZERO, 0x3FFF); a.label("spu_vc_rvr_ok")
        a.sh(T4, 2, S4)
        a.sh(T5, 4, S4)
        a.label("spu_vc_res_vol_rdy")
        a.sll(S3, S2, 1)
        a.move(A0, S3) # restore VOLL
        a.move(A1, T4)
        a.jal("sceSdSetParam")
        a.nop
        a.ori(A0, S3, 0x0100) # restore VOLR
        a.move(A1, T5)
        a.jal("sceSdSetParam")
        a.nop
        a.lhu(A1, 0, S4) # restore PITCH
        a.ori(A0, S3, 0x0200)
        a.jal("sceSdSetParam")
        a.nop
        a.label("spu_vc_res_next")
        a.addiu(S4, S4, 8)
        a.addiu(S2, S2, 1)
        a.b("spu_vc_res_loop")
        a.nop

        # action == 7: STOP_ALL_SFX (halt and clear all polyphonic Voices 2..21 cleanly)
        a.label("spu_vc_chk_act7")
        a.ori(T0, ZERO, 7)
        a.bne(S3, T0, "spu_vc_chk_act2")
        a.nop
        a.la(T0, "bss_sfx_paused")
        a.sw(ZERO, 0, T0)
        a.la(S4, "bss_voice_state")
        a.addiu(S4, S4, 16)
        a.ori(S2, ZERO, 2)
        a.label("spu_vc_stopall_loop")
        a.sltiu(T0, S2, 22)
        a.beq(T0, ZERO, "spu_vc_stopall_koff")
        a.nop
        a.sw(ZERO, 0, S4)
        a.sw(ZERO, 4, S4)
        a.sll(S3, S2, 1)
        a.move(A0, S3); a.move(A1, ZERO); a.jal("sceSdSetParam"); a.nop
        a.ori(A0, S3, 0x0100); a.move(A1, ZERO); a.jal("sceSdSetParam"); a.nop
        a.ori(A0, S3, 0x0200); a.move(A1, ZERO); a.jal("sceSdSetParam"); a.nop
        a.ori(A0, S3, 0x0400); a.move(A1, ZERO); a.jal("sceSdSetParam"); a.nop
        a.addiu(S4, S4, 8)
        a.addiu(S2, S2, 1)
        a.b("spu_vc_stopall_loop")
        a.nop
        a.label("spu_vc_stopall_koff")
        a.ori(A0, ZERO, 0x1600)
        a.li(A1, 0x003FFFFC_u32) # Voices 2..21 bitmask
        a.jal("sceSdSetSwitch")
        a.nop
        a.ori(A0, ZERO, 80)
        a.jal("DelayThread")
        a.nop
        a.ori(A0, ZERO, 0x1600)
        a.move(A1, ZERO)
        a.jal("sceSdSetSwitch")
        a.nop
        a.b("spu_vc_done")
        a.nop

        # Compute S4 = &bss_voice_state[voice] for single-voice actions 0..3:
        a.label("spu_vc_chk_act2")
        a.la(S4, "bss_voice_state")
        a.sll(T0, S2, 3)
        a.addu(S4, S4, T0)

        # action == 2: live stereo volume update without KON/KOFF (respects paused state!)
        a.ori(T0, ZERO, 2)
        a.bne(S3, T0, "spu_vc_chk_act3")
        a.nop
        a.lw(T1, 20, S1)
        a.lw(T2, 24, S1)
        a.lhu(T3, 6, S4)
        a.sh(T1, 2, S4)
        a.sh(T2, 4, S4)
        a.andi(T3, T3, 2)
        a.bne(T3, ZERO, "spu_vc_done") # keep hardware muted while paused
        a.nop
        a.sll(S3, S2, 1)
        a.move(A0, S3)
        a.move(A1, T1)
        a.jal("sceSdSetParam")
        a.nop
        a.ori(A0, S3, 0x0100)
        a.move(A1, T2)
        a.jal("sceSdSetParam")
        a.nop
        a.b("spu_vc_done")
        a.nop

        # action == 3: live pitch update without KON/KOFF (respects paused state!)
        a.label("spu_vc_chk_act3")
        a.ori(T0, ZERO, 3)
        a.bne(S3, T0, "spu_vc_play_or_stop")
        a.nop
        a.lw(T1, 16, S1)
        a.lhu(T3, 6, S4)
        a.sh(T1, 0, S4)
        a.andi(T3, T3, 2)
        a.bne(T3, ZERO, "spu_vc_done")
        a.nop
        a.sll(S3, S2, 1)
        a.ori(A0, S3, 0x0200)
        a.move(A1, T1)
        a.jal("sceSdSetParam")
        a.nop
        a.b("spu_vc_done")
        a.nop

        a.label("spu_vc_play_or_stop")
        a.ori(T0, ZERO, 1)
        # T1 = 1 << S2 (loop shift for pure MIPS I R3000A compatibility)
        a.move(T1, T0)
        a.move(T2, S2)
        a.label("spu_vc_shl")
        a.blez(T2, "spu_vc_shl_done")
        a.nop
        a.sll(T1, T1, 1)
        a.addiu(T2, T2, -1)
        a.b("spu_vc_shl")
        a.nop
        a.label("spu_vc_shl_done")
        a.sw(T1, 28, S1) # save voice_mask at 28(S1) without clobbering vol_r at 24(S1)!
        a.bgtz(S3, "spu_vc_do_play")
        a.nop

        # action == 0 (STOP): clear saved voice state, immediately zero VOLL, VOLR, PITCH, set instant ADSR2 release,
        # and leave SD_S_KOFF asserted for >= 1 SPU2 48 kHz sample (768 IOP cycles) so voice halts immediately!
        a.sw(ZERO, 0, S4)
        a.sw(ZERO, 4, S4)
        a.sll(S3, S2, 1)
        a.move(A0, S3)
        a.move(A1, ZERO)
        a.jal("sceSdSetParam")
        a.nop
        a.ori(A0, S3, 0x0100)
        a.move(A1, ZERO)
        a.jal("sceSdSetParam")
        a.nop
        a.ori(A0, S3, 0x0200)
        a.move(A1, ZERO)
        a.jal("sceSdSetParam")
        a.nop
        a.ori(A0, S3, 0x0400)
        a.move(A1, ZERO)
        a.jal("sceSdSetParam")
        a.nop
        a.ori(A0, ZERO, 0x1600)
        a.lw(A1, 28, S1)
        a.jal("sceSdSetSwitch")
        a.nop
        a.ori(A0, ZERO, 80) # Hold KOFF 80 us (~4 SPU2 48 kHz samples) so hardware latches key-off, then clear!
        a.jal("DelayThread")
        a.nop
        a.ori(A0, ZERO, 0x1600)
        a.move(A1, ZERO)
        a.jal("sceSdSetSwitch")
        a.nop
        a.b("spu_vc_done")
        a.nop

        a.label("spu_vc_do_play")
        # Record active voice parameters in bss_voice_state[voice]
        a.lw(T0, 16, S1) # pitch
        a.lw(T1, 20, S1) # voll
        a.lw(T2, 24, S1) # volr
        a.lw(T3, 12, S1) # lsa (non-zero => looping)
        a.sh(T0, 0, S4)
        a.sh(T1, 2, S4)
        a.sh(T2, 4, S4)
        a.ori(T4, ZERO, 1)
        a.beq(T3, ZERO, "spu_vc_fl_noloop")
        a.nop
        a.ori(T4, T4, 4)
        a.label("spu_vc_fl_noloop")
        # Only track/freeze polyphonic SFX pool voices 2..21 under bss_sfx_paused (leave Video Voice 22 independent)
        a.addiu(T5, S2, -2)
        a.sltiu(T5, T5, 20)
        a.beq(T5, ZERO, "spu_vc_store_fl")
        a.nop
        a.la(T6, "bss_sfx_paused")
        a.lw(T7, 0, T6)
        a.nop
        a.beq(T7, ZERO, "spu_vc_store_fl")
        a.nop
        a.ori(T4, T4, 2) # latch paused if triggered while SFX are paused!
        a.label("spu_vc_store_fl")
        a.sh(T4, 6, S4)
        a.move(S5, T4) # keep flags in S5 across libsd calls

        # Clear any pending KOFF bit before programming new voice parameters and asserting KON
        a.ori(A0, ZERO, 0x1600)
        a.move(A1, ZERO)
        a.jal("sceSdSetSwitch")
        a.nop
        # S3 = (voice << 1) for Core 0 voice register addressing
        a.sll(S3, S2, 1)
        # Program ADSR1 (0x0300 | (v<<1)) = 0x00FF and ADSR2 (0x0400 | (v<<1)) = 0x5FC7 so voice sustains at 100%
        a.ori(A0, S3, 0x0300)
        a.ori(A1, ZERO, 0x00FF)
        a.jal("sceSdSetParam")
        a.nop
        a.ori(A0, S3, 0x0400)
        a.ori(A1, ZERO, 0x5FC7)
        a.jal("sceSdSetParam")
        a.nop
        # SSA (0x2040 | (v << 1)) & LSA (0x2140 | (v << 1))
        a.ori(A0, S3, 0x2040)
        a.lw(A1, 8, S1)
        a.jal("sceSdSetAddr")
        a.nop
        a.lw(A1, 12, S1)
        a.nop
        a.bne(A1, ZERO, "spu_vc_lsa_ok")
        a.nop
        a.lw(A1, 8, S1)
        a.label("spu_vc_lsa_ok")
        a.ori(A0, S3, 0x2140)
        a.jal("sceSdSetAddr")
        a.nop
        # If latched paused (S5 & 2 != 0), program PITCH=0, VOLL=0, VOLR=0 before KON so voice starts frozen at SSA!
        a.andi(T0, S5, 2)
        a.beq(T0, ZERO, "spu_vc_play_live")
        a.nop
        a.ori(A0, S3, 0x0200); a.move(A1, ZERO); a.jal("sceSdSetParam"); a.nop
        a.move(A0, S3); a.move(A1, ZERO); a.jal("sceSdSetParam"); a.nop
        a.ori(A0, S3, 0x0100); a.move(A1, ZERO); a.jal("sceSdSetParam"); a.nop
        a.b("spu_vc_fire_kon")
        a.nop
        a.label("spu_vc_play_live")
        # PITCH (0x0200 | (v << 1))
        a.ori(A0, S3, 0x0200)
        a.lw(A1, 16, S1)
        a.jal("sceSdSetParam")
        a.nop
        # VOLL (0x0000 | (v << 1)) & VOLR (0x0100 | (v << 1))
        a.move(A0, S3)
        a.lw(A1, 20, S1)
        a.jal("sceSdSetParam")
        a.nop
        a.ori(A0, S3, 0x0100)
        a.lw(A1, 24, S1)
        a.jal("sceSdSetParam")
        a.nop
        a.label("spu_vc_fire_kon")
        # Key On (0x1500)
        a.ori(A0, ZERO, 0x1500)
        a.lw(A1, 28, S1)
        a.jal("sceSdSetSwitch")
        a.nop
        a.label("spu_vc_done")
        a.sw(ZERO, 0, S1)
        a.jal("FlushDcache")
        a.nop
        a.b("cio_rpc_done")
        a.nop

        # --- CMD 12: PS2 MECHACON REAL-TIME CLOCK & IOP 36.864 MHz SYSTEM TIME ENTROPY ---
        a.label("chk_cmd_rtc")
        a.ori(T0, ZERO, CMD_READ_RTC)
        a.bne(S0, T0, "chk_cmd_cdvd_bulk")
        a.nop
        a.sw(ZERO, 16, S1)
        a.sw(ZERO, 20, S1)
        a.sw(ZERO, 24, S1)
        a.sw(ZERO, 28, S1)
        a.addiu(A0, S1, 16)
        a.jal("sceCdRC")
        a.nop
        a.addiu(A0, S1, 24)
        a.jal("GetSystemTime")
        a.nop
        # Mix 8-byte BCD clock (16..23(S1)) + 64-bit IOP system time (24..31(S1))
        a.lw(T0, 16, S1) # stat | sec<<8 | min<<16 | hour<<24
        a.lw(T1, 20, S1) # pad  | day<<8 | mon<<16 | year<<24
        a.lw(T2, 24, S1) # sys_clock_lo (36.864 MHz ticks)
        a.lw(T3, 28, S1) # sys_clock_hi
        a.nop
        a.sll(T4, T1, 7)
        a.xor_(T0, T0, T4)
        a.srl(T4, T1, 9)
        a.xor_(T0, T0, T4)
        a.addu(T0, T0, T2)
        a.xor_(T0, T0, T3)
        a.li(T4, 0x9E3779B9_u32)
        a.addu(T0, T0, T4)
        a.srl(T5, T0, 16)
        a.xor_(T0, T0, T5)
        a.li(T4, 0x85EBCA6B_u32)
        a.multu(T0, T4)
        a.mflo(T0)
        a.srl(T5, T0, 13)
        a.xor_(T0, T0, T5)
        a.bne(T0, ZERO, "rtc_nz_ok")
        a.nop
        a.li(T0, 0xC1722026_u32)
        a.label("rtc_nz_ok")
        a.sw(ZERO, 0, S1) # status = 0
        a.sw(T0, 4, S1)   # mixed 32-bit RTC + IOP tick seed
        a.lw(T1, 20, S1)
        a.nop
        a.sw(T1, 8, S1) # raw BCD pad/day/month/year
        a.lw(T2, 16, S1)
        a.nop
        a.sw(T2, 12, S1) # raw BCD stat/sec/min/hour
        a.jal("FlushDcache")
        a.nop
        a.b("cio_rpc_done")
        a.nop

        # --- CMD 13: ZERO-COPY BULK CDVD SECTOR READ (1..32 SECTORS = UP TO 64 KB -> SIF1 DMA) ---
        a.label("chk_cmd_cdvd_bulk")
        a.ori(T0, ZERO, CMD_CDVD_READ_BULK)
        a.bne(S0, T0, "chk_cmd_sring")
        a.nop
        a.lw(S2, 0, S1) # lba
        a.lw(S3, 4, S1) # sector_count (1..32)
        a.la(S5, "bss_cdvd_buf")
        a.move(S7, S5) # return V0 = bss_cdvd_buf so SIF1 DMAs directly into EE dst_ptr!
        a.blez(S3, "cdbulk_fail")
        a.nop
        a.sltiu(T0, S3, 33)
        a.bne(T0, ZERO, "cdbulk_cnt_ok")
        a.nop
        a.ori(S3, ZERO, 32)
        a.label("cdbulk_cnt_ok")

        a.ori(S4, ZERO, 256)
        a.label("cdbulk_retry")
        a.ori(A0, ZERO, 1)
        a.jal("sceCdSync")
        a.nop
        a.bne(V0, ZERO, "cdbulk_busy")
        a.nop
        a.la(A3, "bss_usb_scratch")
        a.ori(T0, ZERO, 5) # trycount=5, spindlctrl=0, datapattern=0 (2048B)
        a.sw(T0, 0, A3)
        a.move(A0, S2)
        a.move(A1, S3)
        a.move(A2, S5)
        a.jal("sceCdRead")
        a.nop
        a.bgtz(V0, "cdbulk_sync")
        a.nop
        a.label("cdbulk_busy")
        a.addiu(S4, S4, -1)
        a.blez(S4, "cdbulk_fail")
        a.nop
        a.ori(A0, ZERO, 1500)
        a.jal("DelayThread")
        a.nop
        a.b("cdbulk_retry")
        a.nop

        a.label("cdbulk_sync")
        a.ori(S4, ZERO, 8000)
        a.label("cdbulk_poll")
        a.ori(A0, ZERO, 1)
        a.jal("sceCdSync")
        a.nop
        a.beq(V0, ZERO, "cdbulk_done")
        a.nop
        a.addiu(S4, S4, -1)
        a.blez(S4, "cdbulk_done")
        a.nop
        a.ori(A0, ZERO, 250)
        a.jal("DelayThread")
        a.nop
        a.b("cdbulk_poll")
        a.nop

        a.label("cdbulk_fail")
        a.sw(ZERO, 0, S5)
        a.sw(ZERO, 4, S5)
        a.sw(ZERO, 8, S5)
        a.sw(ZERO, 12, S5)
        a.label("cdbulk_done")
        a.jal("FlushDcache")
        a.nop
        a.b("cio_rpc_done")
        a.nop

        # --- CMD 14: CONTINUOUS HARDWARE SPU2 STEREO ADPCM RING & NAX MASTER CLOCK ---
        # Request in S1:
        #   0(S1) = op: 0=STOP, 1=START_RESET, 2=PAUSE, 3=RESUME, 4=SET_VOL, 5=PUSH_AND_QUERY
        #   4(S1) = arg0 (op1: pitch_reg | (is_stereo<<16); op4: vol_reg 0..0x3FFF; op5: blocks_per_ch 0..256)
        #   8(S1) = arg1 (op1: base_audio_block; op5: is_stereo 0/1)
        #  0x40(S1) = Left ADPCM slice (blocks * 16 B), followed by Right ADPCM slice (blocks * 16 B)
        # Reply in 0..15(S1):
        #   0(S1) = 0 (OK), 4(S1) = total_played_blocks, 8(S1) = buffered_blocks, 12(S1) = wr_block
        a.label("chk_cmd_sring")
        a.ori(T0, ZERO, CMD_SPU2_STEREO_RING)
        a.bne(S0, T0, "cio_rpc_done")
        a.nop

        a.jal("sring_ensure_spu")
        a.nop
        a.la(S6, "bss_sring_state")
        a.lw(S2, 0, S1) # op
        a.lw(S3, 4, S1) # arg0
        a.lw(S4, 8, S1) # arg1
        a.nop

        # op == 0: STOP
        a.bne(S2, ZERO, "sring_chk_start")
        a.nop
        a.jal("sring_koff_voices")
        a.nop
        a.sw(ZERO, 0, S6)  # active = 0
        a.sw(ZERO, 4, S6)  # wr_block = 0
        a.sw(ZERO, 8, S6)  # total_pushed = 0
        a.sw(ZERO, 12, S6) # total_played = 0
        a.sw(ZERO, 16, S6) # last_nax_blk = 0
        a.b("sring_reply")
        a.nop

        # op == 1: START_RESET (arg0 = pitch_reg | (is_stereo << 16), arg1 = base_audio_block, 12(S1) = vol_reg)
        a.label("sring_chk_start")
        a.ori(T0, ZERO, 1)
        a.bne(S2, T0, "sring_chk_pause")
        a.nop
        a.jal("sring_koff_voices")
        a.nop

        # Fill 16 KB of bss_cdvd_buf with clean ADPCM silence (0x0C, 0x02, 0...) and clear both L & R SPU2 rings
        a.la(S5, "bss_cdvd_buf")
        a.move(T0, S5)
        a.ori(T1, ZERO, 1024)
        a.ori(T2, ZERO, 0x020C)
        a.label("sring_zero_loop")
        a.sw(T2, 0, T0)
        a.sw(ZERO, 4, T0)
        a.sw(ZERO, 8, T0)
        a.sw(ZERO, 12, T0)
        a.addiu(T0, T0, 16)
        a.addiu(T1, T1, -1)
        a.bgtz(T1, "sring_zero_loop")
        a.nop

        a.move(A0, S5)
        a.ori(A1, ZERO, 1024)
        a.li(A2, SRING_LEFT_BASE)
        a.move(A3, ZERO)
        a.jal("sring_write_channel")
        a.nop

        a.move(A0, S5)
        a.ori(A1, ZERO, 1024)
        a.li(A2, SRING_RIGHT_BASE)
        a.move(A3, ZERO)
        a.jal("sring_write_channel")
        a.nop

        a.andi(T0, S3, 0x3FFF) # pitch_reg
        a.bne(T0, ZERO, "sring_p_ok")
        a.nop
        a.ori(T0, ZERO, 0x0800) # 24 kHz fallback
        a.label("sring_p_ok")
        a.srl(T1, S3, 16)
        a.andi(T1, T1, 1) # is_stereo
        a.lw(T2, 12, S1)  # vol_reg (0..0x3FFF)
        a.nop
        a.bgtz(T2, "sring_v_ok")
        a.nop
        a.ori(T2, ZERO, 0x3800)
        a.label("sring_v_ok")

        a.ori(T3, ZERO, 3) # active = 3 (PRIMED: latched at 0x0C000/0x10000 with PITCH=0 until first audio push!)
        a.sw(T3, 0, S6)
        a.sw(ZERO, 4, S6)  # wr_block = 0
        a.sw(S4, 8, S6)    # total_pushed = base_audio_block
        a.sw(S4, 12, S6)   # total_played = base_audio_block
        a.sw(ZERO, 16, S6) # last_nax_blk = 0
        a.sw(T0, 20, S6)   # pitch_reg
        a.sw(T2, 24, S6)   # vol_reg
        a.sw(T1, 28, S6)   # is_stereo

        # Program Voice 22 (Left, 0x0C000) & Voice 23 (Right, 0x10000) ADSR, SSA, LSA, muted/pitch=0, then KON!
        [0x032C, 0x032E].each do |areg|
          a.ori(A0, ZERO, areg); a.ori(A1, ZERO, 0x00FF); a.jal("sceSdSetParam"); a.nop
        end
        [0x042C, 0x042E].each do |areg|
          a.ori(A0, ZERO, areg); a.ori(A1, ZERO, 0x5FC7); a.jal("sceSdSetParam"); a.nop
        end
        a.ori(A0, ZERO, 0x206C); a.li(A1, SRING_LEFT_BASE); a.jal("sceSdSetAddr"); a.nop
        a.ori(A0, ZERO, 0x216C); a.li(A1, SRING_LEFT_BASE); a.jal("sceSdSetAddr"); a.nop
        a.ori(A0, ZERO, 0x206E); a.li(A1, SRING_RIGHT_BASE); a.jal("sceSdSetAddr"); a.nop
        a.ori(A0, ZERO, 0x216E); a.li(A1, SRING_RIGHT_BASE); a.jal("sceSdSetAddr"); a.nop

        [0x002C, 0x012C, 0x022C, 0x002E, 0x012E, 0x022E].each do |zreg|
          a.ori(A0, ZERO, zreg); a.move(A1, ZERO); a.jal("sceSdSetParam"); a.nop
        end
        a.ori(A0, ZERO, 0x1500) # SD_S_KON
        a.lui(A1, 0x00C0)       # Voices 22 & 23 atomically
        a.jal("sceSdSetSwitch")
        a.nop
        a.ori(A0, ZERO, 80)
        a.jal("DelayThread")
        a.nop
        a.ori(A0, ZERO, 0x1500)
        a.move(A1, ZERO)
        a.jal("sceSdSetSwitch")
        a.nop
        a.b("sring_reply")
        a.nop

        # op == 2: PAUSE
        a.label("sring_chk_pause")
        a.ori(T0, ZERO, 2)
        a.bne(S2, T0, "sring_chk_resume")
        a.nop
        a.lw(T1, 0, S6) # active
        a.nop
        a.ori(T2, ZERO, 1)
        a.bne(T1, T2, "sring_reply")
        a.nop
        [0x022C, 0x002C, 0x012C, 0x022E, 0x002E, 0x012E].each do |zreg|
          a.ori(A0, ZERO, zreg); a.move(A1, ZERO); a.jal("sceSdSetParam"); a.nop
        end
        a.ori(T2, ZERO, 2)
        a.sw(T2, 0, S6)
        a.b("sring_reply")
        a.nop

        # op == 3: RESUME
        a.label("sring_chk_resume")
        a.ori(T0, ZERO, 3)
        a.bne(S2, T0, "sring_chk_vol")
        a.nop
        a.lw(T1, 0, S6)
        a.nop
        a.ori(T2, ZERO, 2)
        a.bne(T1, T2, "sring_reply")
        a.nop
        a.ori(A0, ZERO, 0x002C); a.lw(A1, 24, S6); a.jal("sceSdSetParam"); a.nop
        a.ori(A0, ZERO, 0x012E); a.lw(A1, 24, S6); a.jal("sceSdSetParam"); a.nop
        a.ori(A0, ZERO, 0x022C); a.lw(A1, 20, S6); a.jal("sceSdSetParam"); a.nop
        a.ori(A0, ZERO, 0x022E); a.lw(A1, 20, S6); a.jal("sceSdSetParam"); a.nop
        a.ori(T2, ZERO, 1)
        a.sw(T2, 0, S6)
        a.b("sring_reply")
        a.nop

        # op == 4: SET_VOL (arg0 = vol_reg 0..0x3FFF)
        a.label("sring_chk_vol")
        a.ori(T0, ZERO, 4)
        a.bne(S2, T0, "sring_chk_push")
        a.nop
        a.andi(S3, S3, 0x3FFF)
        a.sw(S3, 24, S6)
        a.lw(T1, 0, S6)
        a.nop
        a.ori(T2, ZERO, 1)
        a.bne(T1, T2, "sring_reply")
        a.nop
        a.ori(A0, ZERO, 0x002C); a.move(A1, S3); a.jal("sceSdSetParam"); a.nop
        a.ori(A0, ZERO, 0x012E); a.move(A1, S3); a.jal("sceSdSetParam"); a.nop
        a.b("sring_reply")
        a.nop

        # op == 5: PUSH_AND_QUERY (S3 = blocks_per_ch 0..256, S4 = is_stereo 0/1)
        a.label("sring_chk_push")
        a.ori(T0, ZERO, 5)
        a.bne(S2, T0, "sring_reply")
        a.nop

        # 1) Sample Voice 22 hardware SD_VA_NAX (0x226C) when active == 1
        a.lw(T0, 0, S6)
        a.nop
        a.ori(T1, ZERO, 1)
        a.bne(T0, T1, "sring_do_push")
        a.nop
        a.ori(A0, ZERO, 0x226C)
        a.jal("sceSdGetAddr")
        a.nop
        a.li(T0, SRING_LEFT_BASE)
        a.subu(T1, V0, T0)
        a.sltiu(T2, T1, 0x4000) # within [0x0C000 .. 0x0FFFF]?
        a.beq(T2, ZERO, "sring_do_push")
        a.nop
        a.srl(T1, T1, 4)
        a.andi(T1, T1, 1023) # cur_blk (0..1023)
        a.lw(T2, 16, S6)     # last_nax_blk
        a.nop
        a.subu(T3, T1, T2)
        a.andi(T3, T3, 1023) # delta_blk
        a.sltiu(T4, T3, 768)
        a.beq(T4, ZERO, "sring_do_push")
        a.nop
        a.sw(T1, 16, S6) # last_nax_blk = cur_blk
        a.lw(T5, 12, S6) # total_played
        a.lw(T6, 8, S6)  # total_pushed
        a.nop
        a.addu(T5, T5, T3)
        a.sltu(T7, T6, T5) # total_pushed < total_played?
        a.beq(T7, ZERO, "sring_st_played")
        a.nop
        a.move(T5, T6)
        a.label("sring_st_played")
        a.sw(T5, 12, S6)

        # 2) Optional stereo/mono ADPCM push (S3 = blocks_per_ch)
        a.label("sring_do_push")
        a.blez(S3, "sring_reply")
        a.nop
        a.sltiu(T0, S3, 257)
        a.bne(T0, ZERO, "sring_blk_clamped")
        a.nop
        a.ori(S3, ZERO, 256)
        a.label("sring_blk_clamped")
        a.jal("FlushDcache")
        a.nop

        a.lw(S5, 4, S6) # cur_wr_block
        a.nop
        # Write Left channel (S1 + 0x40 -> SRING_LEFT_BASE)
        a.addiu(A0, S1, 0x40)
        a.move(A1, S3)
        a.li(A2, SRING_LEFT_BASE)
        a.move(A3, S5)
        a.jal("sring_write_channel")
        a.nop

        # Write Right channel (S1 + 0x40 + S3*16 when stereo, else S1 + 0x40 -> SRING_RIGHT_BASE)
        a.addiu(A0, S1, 0x40)
        a.beq(S4, ZERO, "sring_r_src_ok")
        a.nop
        a.sll(T0, S3, 4)
        a.addu(A0, A0, T0)
        a.label("sring_r_src_ok")
        a.move(A1, S3)
        a.li(A2, SRING_RIGHT_BASE)
        a.move(A3, S5)
        a.jal("sring_write_channel")
        a.nop

        # Advance wr_block & total_pushed
        a.addu(T0, S5, S3)
        a.andi(T0, T0, 1023)
        a.sw(T0, 4, S6)
        a.lw(T1, 8, S6)
        a.nop
        a.addu(T1, T1, S3)
        a.sw(T1, 8, S6)

        # If active == 3 (PRIMED), unfreeze VOLL/VOLR & PITCH now that real audio sits at 0x0C000!
        a.lw(T2, 0, S6)
        a.nop
        a.ori(T3, ZERO, 3)
        a.bne(T2, T3, "sring_reply")
        a.nop
        a.ori(A0, ZERO, 0x002C); a.lw(A1, 24, S6); a.jal("sceSdSetParam"); a.nop
        a.ori(A0, ZERO, 0x012E); a.lw(A1, 24, S6); a.jal("sceSdSetParam"); a.nop
        a.ori(A0, ZERO, 0x022C); a.lw(A1, 20, S6); a.jal("sceSdSetParam"); a.nop
        a.ori(A0, ZERO, 0x022E); a.lw(A1, 20, S6); a.jal("sceSdSetParam"); a.nop
        a.ori(T3, ZERO, 1)
        a.sw(T3, 0, S6)

        a.label("sring_reply")
        a.lw(T0, 12, S6) # total_played
        a.lw(T1, 8, S6)  # total_pushed
        a.lw(T2, 4, S6)  # wr_block
        a.nop
        a.subu(T3, T1, T0) # buffered_blocks
        a.bgez(T3, "sring_buf_nonneg")
        a.nop
        a.move(T3, ZERO)
        a.label("sring_buf_nonneg")
        a.sw(ZERO, 0, S1)
        a.sw(T0, 4, S1)
        a.sw(T3, 8, S1)
        a.sw(T2, 12, S1)
        a.jal("FlushDcache")
        a.nop

        a.label("cio_rpc_done")
        a.move(V0, S7)
        a.lw(S7, 24, SP)
        a.lw(S6, 28, SP)
        a.lw(S5, 32, SP)
        a.lw(S4, 36, SP)
        a.lw(S3, 40, SP)
        a.lw(S2, 44, SP)
        a.lw(S1, 48, SP)
        a.lw(S0, 52, SP)
        a.lw(RA, 56, SP)
        a.nop
        a.jr(RA)
        a.addiu(SP, SP, 64)

        # =====================================================================
        # 9. IOP RPC Worker Thread (`cio_rpc_thread`)
        # =====================================================================
        a.label("cio_rpc_thread")
        a.addiu(SP, SP, -40)
        a.sw(RA, 36, SP)

        a.move(A0, ZERO)
        a.jal("sceSifInitRpc")
        a.nop

        a.jal("GetThreadId")
        a.nop
        a.move(A1, V0)
        a.la(A0, "bss_rpc_qd")
        a.jal("sceSifSetRpcQueue")
        a.nop

        # sceSifRegisterRpc(sd, RPC_SERVER_ID, cio_rpc_dispatch, bss_rpc_buf, 0, 0, bss_rpc_qd)
        a.la(A0, "bss_rpc_sd")
        a.li(A1, RPC_SERVER_ID)
        a.la(A2, "cio_rpc_dispatch")
        a.la(A3, "bss_rpc_buf")
        a.sw(ZERO, 16, SP)
        a.sw(ZERO, 20, SP)
        a.la(T0, "bss_rpc_qd")
        a.sw(T0, 24, SP)
        a.jal("sceSifRegisterRpc")
        a.nop

        a.la(A0, "bss_rpc_qd")
        a.jal("sceSifRpcLoop")
        a.nop

        a.lw(RA, 36, SP)
        a.nop
        a.jr(RA)
        a.addiu(SP, SP, 40)

        # =====================================================================
        # 10. Module Entry Point (`_start`)
        # =====================================================================
        a.label("_start")
        a.addiu(SP, SP, -48)
        a.sw(RA, 44, SP)

        # Build ThreadParam at 16(SP): attr=0x02000000, option=0, entry=cio_rpc_thread, stack=0x1000, prio=0x36
        a.lui(T0, 0x0200)
        a.sw(T0, 16, SP)
        a.sw(ZERO, 20, SP)
        a.la(T0, "cio_rpc_thread")
        a.sw(T0, 24, SP)
        a.ori(T0, ZERO, 0x1000)
        a.sw(T0, 28, SP)
        a.ori(T0, ZERO, 0x36)
        a.sw(T0, 32, SP)

        a.addiu(A0, SP, 16)
        a.jal("CreateThread")
        a.nop
        a.blez(V0, "start_fail")
        a.nop

        a.move(A0, V0)
        a.move(A1, ZERO)
        a.jal("StartThread")
        a.nop

        a.move(V0, ZERO) # MODULE_RESIDENT_END = 0
        a.b("start_ret")
        a.nop

        a.label("start_fail")
        a.ori(V0, ZERO, 1) # MODULE_NO_RESIDENT_END = 1

        a.label("start_ret")
        a.lw(RA, 44, SP)
        a.nop
        a.jr(RA)
        a.addiu(SP, SP, 48)

        # =====================================================================
        # 11. IOP Kernel Import Stub Tables (`0x41E00000`)
        # =====================================================================
        a.emit_import_table("loadcore", 0x0101_u32, [{"FlushDcache", 5}])
        a.emit_import_table("sifcmd", 0x0101_u32, [
          {"sceSifInitRpc", 14},
          {"sceSifRegisterRpc", 17},
          {"sceSifSetRpcQueue", 19},
          {"sceSifRpcLoop", 22},
        ])
        a.emit_import_table("thbase", 0x0101_u32, [
          {"CreateThread", 4},
          {"StartThread", 6},
          {"GetThreadId", 20},
          {"GetSystemTime", 31},
          {"DelayThread", 33},
        ])
        a.emit_import_table("cdvdman", 0x0101_u32, [
          {"sceCdRead", 6},
          {"sceCdSync", 11},
          {"sceCdRC", 24},
        ])
        a.emit_import_table("libsd", 0x0104_u32, [
          {"sceSdInit", 4},
          {"sceSdSetParam", 5},
          {"sceSdSetSwitch", 7},
          {"sceSdGetSwitch", 8},
          {"sceSdSetAddr", 9},
          {"sceSdGetAddr", 10},
          {"sceSdVoiceTrans", 17},
          {"sceSdVoiceTransStatus", 20},
        ])

        # Pad .text to 16-byte alignment
        while (a.pc & 15_u32) != 0_u32
          a.nop
        end
        text_size = a.pc
        entry_offset = a.labels["_start"]

        # =====================================================================
        # 12. .bss Layout (zero-initialized by IOP MODLOAD)
        # =====================================================================
        bss_base = text_size
        bss_labels = Hash(String, UInt32).new
        alloc_bss = ->(name : String, bytes : UInt32, align : UInt32) {
          bss_base = (bss_base + align - 1_u32) & ~(align - 1_u32)
          bss_labels[name] = bss_base
          bss_base += bytes
        }
        alloc_bss.call("bss_rpc_qd", 32_u32, 16_u32)
        alloc_bss.call("bss_rpc_sd", 80_u32, 16_u32)
        alloc_bss.call("bss_rpc_buf", 8704_u32, 64_u32)
        alloc_bss.call("bss_cdvd_buf", 65536_u32, 64_u32)
        alloc_bss.call("bss_sring_state", 32_u32, 16_u32)
        alloc_bss.call("bss_smap_inited", 4_u32, 4_u32)
        alloc_bss.call("bss_tx_fifo_ptr", 4_u32, 4_u32)
        alloc_bss.call("bss_tx_bd_idx", 4_u32, 4_u32)
        alloc_bss.call("bss_rx_bd_idx", 4_u32, 4_u32)
        alloc_bss.call("bss_ohci_inited", 4_u32, 4_u32)
        alloc_bss.call("bss_usb_kbd_addr", 16_u32, 4_u32)
        alloc_bss.call("bss_usb_mouse_addr", 16_u32, 4_u32)
        alloc_bss.call("bss_usb_msc_addr", 32_u32, 4_u32)
        alloc_bss.call("bss_ohci_hcca", 512_u32, 16_u32)
        alloc_bss.call("bss_ohci_ed", 64_u32, 16_u32)
        alloc_bss.call("bss_usb_cbw", 64_u32, 16_u32)
        alloc_bss.call("bss_usb_scratch", 128_u32, 16_u32)
        alloc_bss.call("bss_spu_inited", 4_u32, 4_u32)
        alloc_bss.call("bss_sfx_paused", 4_u32, 4_u32)
        alloc_bss.call("bss_voice_state", 256_u32, 16_u32)
        bss_base = (bss_base + 15_u32) & ~15_u32
        bss_size = bss_base - text_size

        a.resolve!(bss_labels)

        # =====================================================================
        # 13. Serialize `ET_SCE_IOPRELEXEC` (0xFF80) ELF Binary
        # =====================================================================
        iopmod_io = IO::Memory.new
        iopmod_io.write_bytes(0xFFFFFFFF_u32, IO::ByteFormat::LittleEndian) # no moduleinfo ptr
        iopmod_io.write_bytes(entry_offset, IO::ByteFormat::LittleEndian)
        iopmod_io.write_bytes(0_u32, IO::ByteFormat::LittleEndian) # gp_value = 0
        iopmod_io.write_bytes(text_size, IO::ByteFormat::LittleEndian)
        iopmod_io.write_bytes(0_u32, IO::ByteFormat::LittleEndian) # data_size = 0
        iopmod_io.write_bytes(bss_size, IO::ByteFormat::LittleEndian)
        iopmod_io.write_bytes(0x0101_u16, IO::ByteFormat::LittleEndian) # version 1.1
        iopmod_io.write("citrine_io\0".to_slice)
        iopmod_bytes = iopmod_io.to_slice

        # File Layout:
        # 0x00..0x33: ELF32 Header (52 bytes)
        # 0x34..0x73: 2 Program Headers (64 bytes)
        # 0x74..    : .iopmod (padded to 16B alignment -> text_file_off)
        # text_off..: .text
        # rel_off.. : .rel.text
        # shstr_off : .shstrtab
        # shdr_off  : 6 Section Headers ([NULL, .iopmod, .text, .rel.text, .bss, .shstrtab])
        iopmod_off = 0x74_u32
        text_file_off = (iopmod_off + iopmod_bytes.size.to_u32 + 15_u32) & ~15_u32
        rel_file_off = text_file_off + text_size
        rel_size = (a.relocs.size * 8).to_u32

        shstr = "\0.iopmod\0.text\0.rel.text\0.bss\0.shstrtab\0"
        shstr_off = rel_file_off + rel_size
        shdr_off = (shstr_off + shstr.bytesize.to_u32 + 3_u32) & ~3_u32

        elf = IO::Memory.new
        # ELF Header
        elf.write(Bytes[0x7F, 0x45, 0x4C, 0x46, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        elf.write_bytes(0xFF80_u16, IO::ByteFormat::LittleEndian) # ET_SCE_IOPRELEXEC
        elf.write_bytes(8_u16, IO::ByteFormat::LittleEndian)      # EM_MIPS
        elf.write_bytes(1_u32, IO::ByteFormat::LittleEndian)      # EV_CURRENT
        elf.write_bytes(entry_offset, IO::ByteFormat::LittleEndian)
        elf.write_bytes(0x34_u32, IO::ByteFormat::LittleEndian) # e_phoff
        elf.write_bytes(shdr_off, IO::ByteFormat::LittleEndian) # e_shoff
        elf.write_bytes(1_u32, IO::ByteFormat::LittleEndian)    # EF_MIPS_NOREORDER
        elf.write_bytes(52_u16, IO::ByteFormat::LittleEndian)   # e_ehsize
        elf.write_bytes(32_u16, IO::ByteFormat::LittleEndian)   # e_phentsize
        elf.write_bytes(2_u16, IO::ByteFormat::LittleEndian)    # e_phnum
        elf.write_bytes(40_u16, IO::ByteFormat::LittleEndian)   # e_shentsize
        elf.write_bytes(6_u16, IO::ByteFormat::LittleEndian)    # e_shnum
        elf.write_bytes(5_u16, IO::ByteFormat::LittleEndian)    # e_shstrndx

        # PHDR[0]: PT_SCE_IOPMOD (0x70000080)
        elf.write_bytes(0x70000080_u32, IO::ByteFormat::LittleEndian)
        elf.write_bytes(iopmod_off, IO::ByteFormat::LittleEndian)
        elf.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
        elf.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
        elf.write_bytes(iopmod_bytes.size.to_u32, IO::ByteFormat::LittleEndian)
        elf.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
        elf.write_bytes(4_u32, IO::ByteFormat::LittleEndian)
        elf.write_bytes(4_u32, IO::ByteFormat::LittleEndian)

        # PHDR[1]: PT_LOAD (1)
        elf.write_bytes(1_u32, IO::ByteFormat::LittleEndian)
        elf.write_bytes(text_file_off, IO::ByteFormat::LittleEndian)
        elf.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
        elf.write_bytes(0_u32, IO::ByteFormat::LittleEndian)
        elf.write_bytes(text_size, IO::ByteFormat::LittleEndian)
        elf.write_bytes(text_size + bss_size, IO::ByteFormat::LittleEndian)
        elf.write_bytes(7_u32, IO::ByteFormat::LittleEndian)
        elf.write_bytes(16_u32, IO::ByteFormat::LittleEndian)

        # .iopmod + padding
        elf.write(iopmod_bytes)
        while elf.pos.to_u32 < text_file_off
          elf.write_byte(0_u8)
        end

        # .text
        a.words.each { |w| elf.write_bytes(w, IO::ByteFormat::LittleEndian) }

        # .rel.text (r_sym = 0)
        a.relocs.each do |(roff, rtype)|
          elf.write_bytes(roff, IO::ByteFormat::LittleEndian)
          elf.write_bytes(rtype & 0xFF_u32, IO::ByteFormat::LittleEndian)
        end

        # .shstrtab + padding
        elf.write(shstr.to_slice)
        while elf.pos.to_u32 < shdr_off
          elf.write_byte(0_u8)
        end

        write_shdr = ->(name_idx : UInt32, sh_type : UInt32, sh_flags : UInt32, sh_addr : UInt32, sh_off : UInt32, sh_sz : UInt32, sh_link : UInt32, sh_info : UInt32, sh_align : UInt32, sh_entsz : UInt32) {
          elf.write_bytes(name_idx, IO::ByteFormat::LittleEndian)
          elf.write_bytes(sh_type, IO::ByteFormat::LittleEndian)
          elf.write_bytes(sh_flags, IO::ByteFormat::LittleEndian)
          elf.write_bytes(sh_addr, IO::ByteFormat::LittleEndian)
          elf.write_bytes(sh_off, IO::ByteFormat::LittleEndian)
          elf.write_bytes(sh_sz, IO::ByteFormat::LittleEndian)
          elf.write_bytes(sh_link, IO::ByteFormat::LittleEndian)
          elf.write_bytes(sh_info, IO::ByteFormat::LittleEndian)
          elf.write_bytes(sh_align, IO::ByteFormat::LittleEndian)
          elf.write_bytes(sh_entsz, IO::ByteFormat::LittleEndian)
        }

        # SHDR 0..5: NULL, .iopmod(1), .text(9), .rel.text(15), .bss(25), .shstrtab(30)
        write_shdr.call(0_u32, 0_u32, 0_u32, 0_u32, 0_u32, 0_u32, 0_u32, 0_u32, 0_u32, 0_u32)
        write_shdr.call(1_u32, 0x70000080_u32, 0_u32, 0_u32, iopmod_off, iopmod_bytes.size.to_u32, 0_u32, 0_u32, 4_u32, 0_u32)
        write_shdr.call(9_u32, 1_u32, 6_u32, 0_u32, text_file_off, text_size, 0_u32, 0_u32, 16_u32, 0_u32)
        write_shdr.call(15_u32, 9_u32, 0_u32, 0_u32, rel_file_off, rel_size, 0_u32, 2_u32, 4_u32, 8_u32)
        write_shdr.call(25_u32, 8_u32, 3_u32, text_size, rel_file_off, bss_size, 0_u32, 0_u32, 16_u32, 0_u32)
        write_shdr.call(30_u32, 3_u32, 0_u32, 0_u32, shstr_off, shstr.bytesize.to_u32, 0_u32, 0_u32, 1_u32, 0_u32)

        res = elf.to_slice.dup
        @@cached_irx = res
        res
      end
    end
  end
end
