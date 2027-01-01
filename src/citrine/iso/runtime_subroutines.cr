require "../mips/mips_emitter"
require "./pad_runtime_payload"
require "./citrine_io_irx_builder"
require "./subroutines/*"

module Citrine
  module ISO
    # Provides reusable leaf MIPS R5900 runtime subroutines and native API stubs
    # for PlayStation 2 Emotion Engine execution.
    class RuntimeSubroutines
      alias MipsEmitter = Citrine::MIPS::MipsEmitter
      include Citrine::MIPS
      STUB_NAMES = [
        "Citrine_VM_Run",
        "Citrine_InitWindow",
        "Citrine_CloseWindow",
        "Citrine_SetVideoMode",
        "Citrine_GetVideoMode",
        "Citrine_BeginDrawing",
        "Citrine_EndDrawing",
        "Citrine_ClearBackground",
        "Citrine_SetBlendMode",
        "Citrine_ClearDepthBuffer",
        "Citrine_SetViewport",
        "Citrine_GSDrawBatch3D",
        "Citrine_GSDrawTexBatch3D",
        "Citrine_OverlayLoad",
        "Citrine_OverlayUnload",
        "Citrine_OverlayCall",
        "Citrine_DrawRectangle",
        "Citrine_DrawCircle",
        "Citrine_DrawLine",
        "Citrine_DrawTriangle",
        "Citrine_DrawQuad",
        "Citrine_DrawText",
        "Citrine_BeginMode3D",
        "Citrine_EndMode3D",
        "Citrine_DrawCube",
        "Citrine_DrawCubeWires",
        "Citrine_DrawGrid",
        "Citrine_DrawMesh",
        "Citrine_LoadModel",
        "Citrine_DrawModel",
        "Citrine_DrawModelEx",
        "Citrine_UnloadModel",
        "Citrine_DrawTriangle3D",
        "Citrine_DrawBillboard",
        "Citrine_GLBegin",
        "Citrine_GLEnd",
        "Citrine_GLVertex",
        "Citrine_GLColor",
        "Citrine_GLTexCoord",
        "Citrine_GLPushMatrix",
        "Citrine_GLPopMatrix",
        "Citrine_GLTranslate",
        "Citrine_GLRotate",
        "Citrine_GLScale",
        "Citrine_GLLoadIdentity",
        "Citrine_GLStateControl",
        "Citrine_LoadTexture",
        "Citrine_DrawTexture",
        "Citrine_UnloadTexture",
        "Citrine_UploadTextureRaw",
        "Citrine_UpdateTextureRaw",
        "Citrine_TextureQuery",
        "Citrine_SetPalette",
        "Citrine_ButtonDown",
        "Citrine_ButtonPressed",
        "Citrine_ButtonReleased",
        "Citrine_GetAnalog",
        "Citrine_SetRumble",
        "Citrine_ActionRegister",
        "Citrine_ActionPressed",
        "Citrine_ActionDown",
        "Citrine_ActionReleased",
        "Citrine_LoadSound",
        "Citrine_PlaySound",
        "Citrine_StopSound",
        "Citrine_UnloadSound",
        "Citrine_SpuUploadRaw",
        "Citrine_SpuVoiceControl",
        "Citrine_AudioPlayLbaStream",
        "Citrine_AudioGetFreeMemory",
        "Citrine_SendSoundCmd",
        "Citrine_PlayCDDA",
        "Citrine_StopCDDA",
        "Citrine_GetCDDAStatus",
        "Citrine_SetVolume",
        "Citrine_AudioSeekStream",
        "Citrine_PauseStream",
        "Citrine_ResumeStream",
        "Citrine_RtcSeed",
        "Citrine_CdvdSeekEntropy",
        "Citrine_SpuStereoRing",
        "Citrine_VideoDecodeCvf2",
        "Citrine_ReadFileSectors",
        "citrine_vm_panic",
        "Citrine_FrameAdvance",
        "Citrine_UafTrap",
        "Citrine_BoundsTrap",
        "Citrine_PointerMalloc",
        "Citrine_PointerMallocAtomic",
        "Citrine_UserPointerMalloc",
        "Citrine_UserPointerMallocAtomic",
        "Citrine_PointerFree",
        "Citrine_PromoteScratchIfNeeded",
        "Citrine_ContextSet",
        "Citrine_ContextClear",
        "Citrine_MemoryStats",
        "Citrine_GCEnable",
        "Citrine_GCDisable",
        "Citrine_GCStats",
        "Citrine_GCCycle",
        "Citrine_ObjectNew",
        "Citrine_ObjectGetField",
        "Citrine_ObjectSetField",
        "Citrine_StructCopy",
        "Citrine_StructEq",
        "Citrine_SpaceshipCmp",
        "Citrine_TypeIsA",
        "Citrine_MemoryIONew",
        "Citrine_MemoryIOWriteByte",
        "Citrine_MemoryIOWrite",
        "Citrine_MemoryIOPuts",
        "Citrine_MemoryIOToS",
        "Citrine_MemoryIORewind",
        "Citrine_MemoryIOPos",
        "Citrine_MemoryIOSize",
        "Citrine_MemoryIOClear",
        "Citrine_MathSin",
        "Citrine_MathCos",
        "Citrine_MathTan",
        "Citrine_MathAtan2",
        "Citrine_MathPow",
        "Citrine_VU0BatchTransform",
        "Citrine_VU0BatchDot",
        "Citrine_VU0VerletIntegrate",
        "Citrine_SpatialGridStep",
        "Citrine_VU0Verlet3DIntegrate",
        "Citrine_Verlet3DSolveConstraints",
        "Citrine_VU0ParticleStep3D",
        "Citrine_GSFlushParticles3D",
        "Citrine_ShadeMeshLights",
        "Citrine_RaytraceScene",
        "Citrine_ArrayNew",
        "Citrine_StaticArrayNew",
        "Citrine_ArrayGet",
        "Citrine_ArraySet",
        "Citrine_ArrayPush",
        "Citrine_ArrayPop",
        "Citrine_ArrayClear",
        "Citrine_ArraySize",
        "Citrine_ArrayDeleteAt",
        "Citrine_ArraySort",
        "Citrine_HashNew",
        "Citrine_HashGet",
        "Citrine_HashGetNil",
        "Citrine_HashSet",
        "Citrine_HashDelete",
        "Citrine_HashHasKey",
        "Citrine_HashKeys",
        "Citrine_HashValues",
        "Citrine_HashSize",
        "Citrine_ToString",
        "Citrine_StrBufBegin",
        "Citrine_StrBufAppendStr",
        "Citrine_StrBufAppendVal",
        "Citrine_StrBufFinishHeap",
        "Citrine_StrBufFinishScratch",
        "Citrine_ValEq",
        "Citrine_StringAlloc",
        "Citrine_StrCmp",
        "Citrine_StringStrip",
        "Citrine_StringUpcase",
        "Citrine_StringDowncase",
        "Citrine_StringStartsWith",
        "Citrine_StringEndsWith",
        "Citrine_StringIncludes",
        "Citrine_StringConcat",
        "Citrine_StringSplit",
        "Citrine_StringSlice",
        "Citrine_StringReplace",
        "Citrine_StringByteAt",
        "Citrine_StringToI",
        "Citrine_StringToF",
        "Citrine_StringChomp",
        "Citrine_RegexNew",
        "Citrine_RegexMatch",
        "Citrine_FiberSpawn",
        "Citrine_FiberYield",
        "Citrine_StepFibers",
        "Citrine_ChannelNew",
        "Citrine_ChannelSend",
        "Citrine_ChannelRecv",
        "Citrine_ChannelTryRecv",
        "Citrine_ExcPush",
        "Citrine_ExcPop",
        "Citrine_ExcRaise",
        "Citrine_ProcNew",
        "Citrine_ProcCall",
        "Citrine_PeripheralProbe",
        "Citrine_McGetInfo",
        "Citrine_McFormat",
        "Citrine_McWriteIconSys",
        "Citrine_BlockReadSectors",
        "Citrine_BlockWriteSectors",
        "Citrine_Fat32Format",
        "Citrine_Fat32FreeSpaceKB",
        "Citrine_FsReadFile",
        "Citrine_FsReadChunk",
        "Citrine_CdvdReadSectors",
        "Citrine_VfsControl",
        "Citrine_FsWriteFile",
        "Citrine_FsExists",
        "Citrine_FsSize",
        "Citrine_FsDelete",
        "Citrine_FsMkdir",
        "Citrine_FsListDir",
        "Citrine_UsbPollHid",
        "Citrine_UsbKeyQuery",
        "Citrine_UsbMouseQuery",
        "Citrine_EyeToyControl",
        "Citrine_EyeToyCapture",
        "Citrine_NetMacString",
        "Citrine_NetConfigure",
        "Citrine_NetGetIpString",
        "Citrine_UdpOpen",
        "Citrine_UdpSendTo",
        "Citrine_UdpRecv",
        "Citrine_TcpConnect",
        "Citrine_TcpSend",
        "Citrine_TcpRecvOrClose",
      ]

      # Emits DMAC Channel 2 wait loop
      def self.emit_dma02_wait(emitter : MipsEmitter)
        emitter.label("dma02_wait")
        emitter.lui(T8, 0x1000)
        emitter.ori(T8, T8, 0xa000)
        emitter.label("dma02_wait_loop")
        emitter.lw(T9, 0, T8)
        emitter.andi(T9, T9, 0x100)
        emitter.bnez(T9, "dma02_wait_loop")
        emitter.nop
        emitter.jr(RA)
        emitter.nop
      end

      # Emits DMAC master reset
      def self.emit_dma_reset(emitter : MipsEmitter)
        emitter.label("dma_reset")
        emitter.lui(T8, 0x1000)
        emitter.ori(T8, T8, 0xa000)
        emitter.sw(ZERO, 0, T8)
        emitter.sw(ZERO, 0x10, T8)
        emitter.sw(ZERO, 0x30, T8)
        emitter.sw(ZERO, 0x40, T8)
        emitter.sw(ZERO, 0x50, T8)
        emitter.lui(T7, 0x1000)
        emitter.ori(T7, T7, 0xe000)
        emitter.ori(T6, ZERO, 0xff1f)
        emitter.sw(T6, 0x10, T7)
        emitter.sw(ZERO, 0, T7)
        emitter.sw(ZERO, 0x20, T7)
        emitter.sw(ZERO, 0x30, T7)
        emitter.sw(ZERO, 0x40, T7)
        emitter.sw(ZERO, 0x50, T7)
        emitter.lw(T6, 0, T7)
        emitter.ori(T6, T6, 1)
        emitter.sw(T6, 0, T7)
        emitter.jr(RA)
        emitter.nop
      end

      # Emits console logging routine: PCSX2 SYSCALL_print (0x75) for RDRAM strings (preserving full ASCII 0x20..0x7E
      # including '~' without duplicate output) and EE SIO UART (0x1000f180) fallback for SPRAM strings.
      def self.emit_debug_puts(emitter : MipsEmitter)
        emitter.label("debug_puts")
        emitter.bnez(A0, "debug_puts_not_null")
        emitter.nop
        emitter.jr(RA)
        emitter.nop

        emitter.label("debug_puts_not_null")
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)
        emitter.sw(S0, 24, SP)
        emitter.sw(A0, 20, SP)

        # Measure last character to check whether trailing '\n' is needed
        emitter.move(S0, A0)
        emitter.move(T5, ZERO)
        emitter.label("dbg_scan_loop")
        emitter.lbu(T6, 0, S0)
        emitter.beqz(T6, "dbg_scan_done")
        emitter.nop
        emitter.move(T5, T6)
        emitter.addiu(S0, S0, 1)
        emitter.j("dbg_scan_loop")
        emitter.nop
        emitter.label("dbg_scan_done")

        # Main RDRAM (< 0x02000000): use Syscall 0x75 so '~' (0x7E) is preserved and lines are emitted once
        emitter.lw(A0, 20, SP)
        emitter.lui(T7, 0x0200)
        emitter.sltu(T7, A0, T7)
        emitter.beqz(T7, "dbg_sio_fallback")
        emitter.nop
        emitter.ori(V1, ZERO, 0x75)
        emitter.syscall_inst
        emitter.nop
        emitter.ori(T6, ZERO, 0x0A)
        emitter.beq(T5, T6, "dbg_puts_ret")
        emitter.nop
        emitter.jump("after_dbg_nl")
        emitter.label("dbg_puts_nl_str")
        emitter.emit_string("\n")
        emitter.label("after_dbg_nl")
        emitter.la(A0, "dbg_puts_nl_str")
        emitter.ori(V1, ZERO, 0x75)
        emitter.syscall_inst
        emitter.nop
        emitter.jump("dbg_puts_ret")

        # SPRAM (>= 0x70000000): fallback to EE SIO UART (0x1000f180)
        emitter.label("dbg_sio_fallback")
        emitter.lui(T8, 0x1000)
        emitter.ori(T8, T8, 0xf180)
        emitter.lw(S0, 20, SP)
        emitter.label("sio_loop")
        emitter.lbu(T6, 0, S0)
        emitter.beqz(T6, "sio_done")
        emitter.nop
        emitter.sb(T6, 0, T8)
        emitter.addiu(S0, S0, 1)
        emitter.j("sio_loop")
        emitter.nop
        emitter.label("sio_done")
        emitter.ori(T6, ZERO, 0x0A)
        emitter.beq(T5, T6, "dbg_puts_ret")
        emitter.nop
        emitter.sb(T6, 0, T8)

        emitter.label("dbg_puts_ret")
        emitter.lw(RA, 28, SP)
        emitter.lw(S0, 24, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 32)
      end

      # Emits hardware SPRAM, Scratch/Pad Boundary & Stack Canary validator:
      #   0x70000000 == 0xDEADBEEF (Primary SPRAM Canary)
      #   0x70003000 == 0xCAFEBABE (Mid SPRAM Canary)
      #   0x70003FFC == 0xDEADC0DE (End SPRAM Canary)
      #   0x0047FFF0 == 0xC1725C2A (Tier-1 Scratch / .pad Boundary Canary)
      #   0x01F00000 == 0xBEEFCAFE (Main EE Stack Bottom Canary)
      def self.emit_canary_check(emitter : MipsEmitter, canary_err_addr : UInt32)
        emitter.label("Citrine_CheckCanary")
        emitter.lui(T0, 0x7000)
        emitter.lw(T1, 0, T0)
        emitter.lui(T2, 0xDEAD)
        emitter.ori(T2, T2, 0xBEEF)
        emitter.bne(T1, T2, "canary_corrupted_trap")
        emitter.nop
        emitter.lw(T1, 0x3000, T0)
        emitter.lui(T2, 0xCAFE)
        emitter.ori(T2, T2, 0xBABE)
        emitter.bne(T1, T2, "canary_corrupted_trap")
        emitter.nop
        emitter.lw(T1, 0x3FFC, T0)
        emitter.lui(T2, 0xDEAD)
        emitter.ori(T2, T2, 0xC0DE)
        emitter.bne(T1, T2, "canary_corrupted_trap")
        emitter.nop
        emitter.lui(T0, 0x0048)
        emitter.lw(T1, -16, T0)
        emitter.lui(T2, 0xC172)
        emitter.ori(T2, T2, 0x5C2A)
        emitter.bne(T1, T2, "canary_corrupted_trap")
        emitter.nop
        emitter.lui(T0, 0x01F0)
        emitter.lw(T1, 0, T0)
        emitter.lui(T2, 0xBEEF)
        emitter.ori(T2, T2, 0xCAFE)
        emitter.bne(T1, T2, "canary_corrupted_trap")
        emitter.nop
        emitter.jr(RA)
        emitter.nop

        emitter.label("canary_corrupted_trap")
        emitter.addiu(SP, SP, -32)
        emitter.sw(RA, 28, SP)
        if canary_err_addr > 0_u32
          emitter.li(A0, canary_err_addr)
          emitter.call("debug_puts")
          emitter.li(A0, canary_err_addr)
          emitter.call("citrine_vm_panic")
        end
        emitter.lw(RA, 28, SP)
        emitter.jr(RA)
        emitter.addiu(SP, SP, 32)
      end

      STUB_SET = STUB_NAMES.to_set

      # Maps internal cross-subroutine helper labels to the top-level STUB_NAMES entry that defines them.
      def self.resolve_stub_owner(label : String) : String?
        return label if STUB_SET.includes?(label)
        return "Citrine_FrameAdvance" if label == "Citrine_FrameRetreat"
        return "Citrine_PointerMalloc" if label == "Citrine_HeapAlloc" || label == "Citrine_HeapAllocPreWm" || label == "Citrine_HeapAllocCore"
        return "Citrine_PromoteScratchIfNeeded" if label == "Citrine_PromoteScratchPreWm" || label == "Citrine_PromoteScratchCore"
        return "Citrine_GCCycle" if label == "gc_drain_worklist" || label == "gc_mark_range" || label == "gc_poison_payload"
        return "Citrine_ToString" if label == "ts_format_to_ptr"
        return "Citrine_HashNew" if label == "citrine_hash_compute"
        return "Citrine_StepFibers" if label == "citrine_fiber_exit"
        return "Citrine_BeginMode3D" if label == "Citrine_Project3D"
        return "Citrine_RegexMatch" if label.starts_with?("Citrine_Regex")
        return "Citrine_PeripheralProbe" if label.starts_with?("cio_") || label.starts_with?("fat32_") || label.starts_with?("str_iop_")
        return "Citrine_NetMacString" if label.starts_with?("net_")
        return "Citrine_UploadTextureRaw" if label.starts_with?("gs_tex_")
        return "Citrine_LoadSound" if label.starts_with?("spu_sfx_")
        return "Citrine_OverlayUnload" if label.starts_with?("ovl_")
        return "Citrine_GLStateControl" if label.starts_with?("gl3d_")
        return "Citrine_ShadeMeshLights" if label.starts_with?("ltk_")
        return "Citrine_RaytraceScene" if label.starts_with?("rtk_")
        if owner = resolve_c_runtime_shim_owner(label)
          return owner
        end
        nil
      end

      # Emits a single native API stub on demand
      def self.emit_single_stub(
        sname : String,
        emitter : MipsEmitter,
        profile : ProgramProfile? = nil,
        digit_table_addr : UInt32 = 0_u32,
        sched_addr : UInt32 = 0_u32,
        button_msg_addrs : Hash(String, UInt32) = Hash(String, UInt32).new,
        font_table_addr : UInt32 = 0_u32,
        texture_table_addr : UInt32 = 0_u32,
      )
        return if emitter.labels.has_key?(sname)
        emitter.label(sname)
        handled = emit_input_stub(sname, emitter, profile, button_msg_addrs) ||
                  emit_graphics_stub(sname, emitter, profile, digit_table_addr, font_table_addr, texture_table_addr, sched_addr, button_msg_addrs) ||
                  emit_audio_stub(sname, emitter, profile) ||
                  emit_gc_stub(sname, emitter, profile) ||
                  emit_objects_stub(sname, emitter, profile) ||
                  emit_vu0_physics_stub(sname, emitter, profile) ||
                  emit_vu0_3d_kernels_stub(sname, emitter, profile) ||
                  emit_lighting_kernel_stub(sname, emitter, profile) ||
                  emit_raytracer_kernel_stub(sname, emitter, profile) ||
                  emit_collections_stub(sname, emitter, profile) ||
                  emit_strings_stub(sname, emitter, profile) ||
                  emit_concurrency_stub(sname, emitter, profile, sched_addr) ||
                  emit_overlay_stub(sname, emitter, profile) ||
                  emit_peripherals_stub(sname, emitter, profile) ||
                  emit_c_runtime_shim_stub(sname, emitter, profile)

        unless handled
          emitter.addiu(SP, SP, -32)
          emitter.sw(RA, 28, SP)
          emitter.ori(V0, ZERO, 0)
          emitter.lw(RA, 28, SP)
          emitter.jr(RA)
          emitter.addiu(SP, SP, 32)
        end
      end

      # Emits all native API stubs (used for standalone full-symbol runner templates)
      def self.emit_native_stubs(emitter : MipsEmitter, profile : ProgramProfile? = nil, digit_table_addr : UInt32 = 0_u32, sched_addr : UInt32 = 0_u32, button_msg_addrs : Hash(String, UInt32) = Hash(String, UInt32).new, font_table_addr : UInt32 = 0_u32, texture_table_addr : UInt32 = 0_u32)
        STUB_NAMES.each do |sname|
          emit_single_stub(sname, emitter, profile, digit_table_addr, sched_addr, button_msg_addrs, font_table_addr, texture_table_addr)
        end
      end

      # Emits Citrine_InlineAsm_Block if user source code contained inline assembly words
      def self.emit_inline_asm(emitter : MipsEmitter, words : Array(UInt32))
        return if words.empty?
        emitter.label("Citrine_InlineAsm_Block")
        words.each do |w|
          emitter.emit(w)
        end
        emitter.jr(RA)
        emitter.nop
      end

      # Dynamically updates 13 font quads for a single digit slot in uncached GIF packet memory
      def self.emit_digit_quad_updater(emitter : MipsEmitter, digit_table_addr : UInt32)
        if digit_table_addr == 0_u32
          emitter.label("update_digit_quads")
          emitter.jr(RA)
          emitter.nop
          return
        end
        emitter.label("update_digit_quads")
        # a0 = digit (0..9) or >= 10 for blank slot
        # a1 = base_pos ((y << 4 << 16) | (x << 4))
        # a2 = dst_quad_ptr (uncached address of first quad)

        emitter.ori(T1, ZERO, 10)
        emitter.sltu(T2, A0, T1)
        emitter.bnez(T2, "udq_valid_digit")
        emitter.nop

        # Blank slot: zero out all 13 quads
        emitter.ori(T5, ZERO, 13)
        emitter.label("udq_blank_loop")
        emitter.sw(ZERO, 16, A2) # RGBAQ = 0 (alpha = 0, transparent)
        emitter.sw(ZERO, 32, A2) # XYZ3 = 0
        emitter.sw(ZERO, 48, A2) # XYZ2 = 0
        emitter.addiu(A2, A2, 64)
        emitter.addiu(T5, T5, -1)
        emitter.bnez(T5, "udq_blank_loop")
        emitter.nop
        emitter.jr(RA)
        emitter.nop

        emitter.label("udq_valid_digit")
        # src_ptr = digit_table_addr + digit * 104
        emitter.sll(T1, A0, 6) # d * 64
        emitter.sll(T2, A0, 5) # d * 32
        emitter.sll(T3, A0, 3) # d * 8
        emitter.addu(T1, T1, T2)
        emitter.addu(T1, T1, T3) # T1 = d * 104
        emitter.li(T4, digit_table_addr)
        emitter.addu(T4, T4, T1)  # T4 = src_ptr in digit table
        emitter.ori(T5, ZERO, 13) # 13 quads per digit slot

        emitter.label("udq_loop")
        emitter.lw(T1, 0, T4)         # XYZ3_delta
        emitter.lw(T2, 4, T4)         # XYZ2_delta
        emitter.beqz(T2, "udq_empty") # XYZ2_delta is non-zero for any active quad
        emitter.nop
        emitter.sllv(T1, T1, A3) # Scale delta: << 1 for scale=2, << 0 for scale=1
        emitter.sllv(T2, T2, A3)
        emitter.addu(T1, T1, A1)    # XYZ3 = base_pos + delta
        emitter.addu(T2, T2, A1)    # XYZ2 = base_pos + delta
        emitter.lui(T3, 0x80FF)     # RGBA: Alpha=0x80, Blue=0xFF
        emitter.ori(T3, T3, 0xFFFF) # Green=0xFF, Red=0xFF
        emitter.sw(T3, 16, A2)      # Store RGBA at quad + 16 (opaque white)
        emitter.sw(T1, 32, A2)      # Store XYZ3 at quad + 32
        emitter.sw(T2, 48, A2)      # Store XYZ2 at quad + 48
        emitter.jump("udq_next")
        emitter.nop

        emitter.label("udq_empty")
        emitter.sw(ZERO, 16, A2) # RGBAQ = 0 (alpha = 0, transparent)
        emitter.sw(ZERO, 32, A2) # Empty quad: XYZ3 = 0
        emitter.sw(ZERO, 48, A2) # Empty quad: XYZ2 = 0

        emitter.label("udq_next")
        emitter.addiu(T4, T4, 8)  # Next entry in digit table (8 bytes)
        emitter.addiu(A2, A2, 64) # Next quad in GIF packet (64 bytes)
        emitter.addiu(T5, T5, -1)
        emitter.bnez(T5, "udq_loop")
        emitter.nop

        emitter.jr(RA)
        emitter.nop
      end
    end
  end
end
