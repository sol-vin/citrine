require "../mips_compiler"

module Citrine
  module ISO
    class MipsCompiler
      record NativeAbiSpec, stub : String, argc : Int32

      # Declarative table for standard MIPS O32/N32-like Citrine native ABI calls:
      # Arguments 0..3 -> $a0..$a3; Arguments 4+ -> 16($sp), 20($sp), ...; Result -> $v0 stored at (dst * 4)($fp).
      NATIVE_ABI_TABLE = {
        # Graphics & 2D/3D/GL
        NativeId::InitWindow       => NativeAbiSpec.new("Citrine_InitWindow", 3),
        NativeId::CloseWindow      => NativeAbiSpec.new("Citrine_CloseWindow", 0),
        NativeId::SetVideoMode     => NativeAbiSpec.new("Citrine_SetVideoMode", 1),
        NativeId::GetVideoMode     => NativeAbiSpec.new("Citrine_GetVideoMode", 0),
        NativeId::BeginDrawing     => NativeAbiSpec.new("Citrine_BeginDrawing", 0),
        NativeId::EndDrawing       => NativeAbiSpec.new("Citrine_EndDrawing", 0),
        NativeId::ClearBackground  => NativeAbiSpec.new("Citrine_ClearBackground", 1),
        NativeId::SetBlendMode     => NativeAbiSpec.new("Citrine_SetBlendMode", 1),
        NativeId::ClearDepthBuffer => NativeAbiSpec.new("Citrine_ClearDepthBuffer", 0),
        NativeId::SetViewport      => NativeAbiSpec.new("Citrine_SetViewport", 5),
        NativeId::GSDrawBatch3D    => NativeAbiSpec.new("Citrine_GSDrawBatch3D", 1),
        NativeId::GSDrawTexBatch3D => NativeAbiSpec.new("Citrine_GSDrawTexBatch3D", 2),
        NativeId::ShadeMeshLights  => NativeAbiSpec.new("Citrine_ShadeMeshLights", 2),
        NativeId::RaytraceScene    => NativeAbiSpec.new("Citrine_RaytraceScene", 1),
        NativeId::OverlayLoad      => NativeAbiSpec.new("Citrine_OverlayLoad", 2),
        NativeId::OverlayUnload    => NativeAbiSpec.new("Citrine_OverlayUnload", 0),
        NativeId::OverlayCall      => NativeAbiSpec.new("Citrine_OverlayCall", 1),
        NativeId::DrawRectangle    => NativeAbiSpec.new("Citrine_DrawRectangle", 5),
        NativeId::DrawCircle       => NativeAbiSpec.new("Citrine_DrawCircle", 4),
        NativeId::DrawLine         => NativeAbiSpec.new("Citrine_DrawLine", 5),
        NativeId::DrawTriangle     => NativeAbiSpec.new("Citrine_DrawTriangle", 7),
        NativeId::DrawQuad         => NativeAbiSpec.new("Citrine_DrawQuad", 9),
        NativeId::DrawText         => NativeAbiSpec.new("Citrine_DrawText", 5),
        NativeId::BeginMode3D      => NativeAbiSpec.new("Citrine_BeginMode3D", 1),
        NativeId::EndMode3D        => NativeAbiSpec.new("Citrine_EndMode3D", 0),
        NativeId::DrawGrid         => NativeAbiSpec.new("Citrine_DrawGrid", 2),
        NativeId::GLStateControl   => NativeAbiSpec.new("Citrine_GLStateControl", 3),
        NativeId::GLBegin          => NativeAbiSpec.new("Citrine_GLBegin", 1),
        NativeId::GLEnd            => NativeAbiSpec.new("Citrine_GLEnd", 0),
        NativeId::GLVertex         => NativeAbiSpec.new("Citrine_GLVertex", 3),
        NativeId::GLColor          => NativeAbiSpec.new("Citrine_GLColor", 1),
        NativeId::GLTexCoord       => NativeAbiSpec.new("Citrine_GLTexCoord", 2),
        NativeId::GLPushMatrix     => NativeAbiSpec.new("Citrine_GLPushMatrix", 0),
        NativeId::GLPopMatrix      => NativeAbiSpec.new("Citrine_GLPopMatrix", 0),
        NativeId::GLTranslate      => NativeAbiSpec.new("Citrine_GLTranslate", 3),
        NativeId::GLRotate         => NativeAbiSpec.new("Citrine_GLRotate", 4),
        NativeId::GLScale          => NativeAbiSpec.new("Citrine_GLScale", 3),
        NativeId::GLLoadIdentity   => NativeAbiSpec.new("Citrine_GLLoadIdentity", 0),
        NativeId::LoadTexture      => NativeAbiSpec.new("Citrine_LoadTexture", 1),
        NativeId::UnloadTexture    => NativeAbiSpec.new("Citrine_UnloadTexture", 1),
        NativeId::UploadTextureRaw => NativeAbiSpec.new("Citrine_UploadTextureRaw", 6),
        NativeId::UpdateTextureRaw => NativeAbiSpec.new("Citrine_UpdateTextureRaw", 3),
        NativeId::TextureQuery     => NativeAbiSpec.new("Citrine_TextureQuery", 2),
        NativeId::SetPalette       => NativeAbiSpec.new("Citrine_SetPalette", 1),

        # Audio & Streaming
        NativeId::LoadSound          => NativeAbiSpec.new("Citrine_LoadSound", 1),
        NativeId::PlaySound          => NativeAbiSpec.new("Citrine_PlaySound", 1),
        NativeId::StopSound          => NativeAbiSpec.new("Citrine_StopSound", 1),
        NativeId::AudioUnloadSound   => NativeAbiSpec.new("Citrine_UnloadSound", 1),
        NativeId::SpuUploadRaw       => NativeAbiSpec.new("Citrine_SpuUploadRaw", 3),
        NativeId::SpuVoiceControl    => NativeAbiSpec.new("Citrine_SpuVoiceControl", 6),
        NativeId::AudioPlayLbaStream => NativeAbiSpec.new("Citrine_AudioPlayLbaStream", 3),
        NativeId::AudioGetFreeMemory => NativeAbiSpec.new("Citrine_AudioGetFreeMemory", 0),
        NativeId::AudioPlayCDDA      => NativeAbiSpec.new("Citrine_PlaySound", 1),
        NativeId::AudioGetCDDAStatus => NativeAbiSpec.new("Citrine_GetCDDAStatus", 0),
        NativeId::AudioSetVolume     => NativeAbiSpec.new("Citrine_SetVolume", 1),
        NativeId::AudioSeekStream    => NativeAbiSpec.new("Citrine_AudioSeekStream", 1),
        NativeId::AudioPauseStream   => NativeAbiSpec.new("Citrine_PauseStream", 0),
        NativeId::AudioResumeStream  => NativeAbiSpec.new("Citrine_ResumeStream", 0),
        NativeId::SpuStereoRing      => NativeAbiSpec.new("Citrine_SpuStereoRing", 6),
        NativeId::VideoDecodeCvf2    => NativeAbiSpec.new("Citrine_VideoDecodeCvf2", 5),
        NativeId::ReadFileSectors    => NativeAbiSpec.new("Citrine_ReadFileSectors", 4),

        # DualShock 2 Input & Entropy
        NativeId::ButtonDown      => NativeAbiSpec.new("Citrine_ButtonDown", 2),
        NativeId::ButtonPressed   => NativeAbiSpec.new("Citrine_ButtonPressed", 2),
        NativeId::ButtonReleased  => NativeAbiSpec.new("Citrine_ButtonReleased", 2),
        NativeId::GetAnalog       => NativeAbiSpec.new("Citrine_GetAnalog", 2),
        NativeId::SetRumble       => NativeAbiSpec.new("Citrine_SetRumble", 3),
        NativeId::ActionPressed   => NativeAbiSpec.new("Citrine_ActionPressed", 1),
        NativeId::ActionDown      => NativeAbiSpec.new("Citrine_ActionDown", 1),
        NativeId::ActionReleased  => NativeAbiSpec.new("Citrine_ActionReleased", 1),
        NativeId::ActionRegister  => NativeAbiSpec.new("Citrine_ActionRegister", 3),
        NativeId::RtcSeed         => NativeAbiSpec.new("Citrine_RtcSeed", 1),
        NativeId::CdvdSeekEntropy => NativeAbiSpec.new("Citrine_CdvdSeekEntropy", 1),

        # Collections, Objects, GC, Strings & Math
        NativeId::ArrayNew                 => NativeAbiSpec.new("Citrine_ArrayNew", 1),
        NativeId::ArrayGet                 => NativeAbiSpec.new("Citrine_ArrayGet", 2),
        NativeId::ArraySet                 => NativeAbiSpec.new("Citrine_ArraySet", 3),
        NativeId::ArrayPush                => NativeAbiSpec.new("Citrine_ArrayPush", 2),
        NativeId::ArrayPop                 => NativeAbiSpec.new("Citrine_ArrayPop", 1),
        NativeId::ArraySize                => NativeAbiSpec.new("Citrine_ArraySize", 1),
        NativeId::ArrayClear               => NativeAbiSpec.new("Citrine_ArrayClear", 1),
        NativeId::ArrayDeleteAt            => NativeAbiSpec.new("Citrine_ArrayDeleteAt", 2),
        NativeId::ArraySort                => NativeAbiSpec.new("Citrine_ArraySort", 1),
        NativeId::StaticArrayNew           => NativeAbiSpec.new("Citrine_StaticArrayNew", 2),
        NativeId::StaticArrayGet           => NativeAbiSpec.new("Citrine_ArrayGet", 2),
        NativeId::StaticArraySet           => NativeAbiSpec.new("Citrine_ArraySet", 3),
        NativeId::StaticArraySize          => NativeAbiSpec.new("Citrine_ArraySize", 1),
        NativeId::HashKeys                 => NativeAbiSpec.new("Citrine_HashKeys", 1),
        NativeId::HashValues               => NativeAbiSpec.new("Citrine_HashValues", 1),
        NativeId::HashSize                 => NativeAbiSpec.new("Citrine_HashSize", 1),
        NativeId::HashNew                  => NativeAbiSpec.new("Citrine_HashNew", 1),
        NativeId::HashGet                  => NativeAbiSpec.new("Citrine_HashGet", 2),
        NativeId::HashGetNil               => NativeAbiSpec.new("Citrine_HashGet", 2),
        NativeId::HashSet                  => NativeAbiSpec.new("Citrine_HashSet", 3),
        NativeId::HashDelete               => NativeAbiSpec.new("Citrine_HashDelete", 2),
        NativeId::HashHasKey               => NativeAbiSpec.new("Citrine_HashHasKey", 2),
        NativeId::MemoryIONew              => NativeAbiSpec.new("Citrine_MemoryIONew", 1),
        NativeId::MemoryIOWriteByte        => NativeAbiSpec.new("Citrine_MemoryIOWriteByte", 2),
        NativeId::MemoryIOWrite            => NativeAbiSpec.new("Citrine_MemoryIOWrite", 2),
        NativeId::MemoryIOPuts             => NativeAbiSpec.new("Citrine_MemoryIOPuts", 2),
        NativeId::MemoryIOToS              => NativeAbiSpec.new("Citrine_MemoryIOToS", 1),
        NativeId::MemoryIORewind           => NativeAbiSpec.new("Citrine_MemoryIORewind", 1),
        NativeId::MemoryIOPos              => NativeAbiSpec.new("Citrine_MemoryIOPos", 1),
        NativeId::MemoryIOSize             => NativeAbiSpec.new("Citrine_MemoryIOSize", 1),
        NativeId::MemoryIOClear            => NativeAbiSpec.new("Citrine_MemoryIOClear", 1),
        NativeId::ObjectNew                => NativeAbiSpec.new("Citrine_ObjectNew", 3),
        NativeId::ObjectGetField           => NativeAbiSpec.new("Citrine_ObjectGetField", 2),
        NativeId::ObjectSetField           => NativeAbiSpec.new("Citrine_ObjectSetField", 3),
        NativeId::StructCopy               => NativeAbiSpec.new("Citrine_StructCopy", 1),
        NativeId::StructEq                 => NativeAbiSpec.new("Citrine_StructEq", 2),
        NativeId::SpaceshipCmp             => NativeAbiSpec.new("Citrine_SpaceshipCmp", 2),
        NativeId::TypeIsA                  => NativeAbiSpec.new("Citrine_TypeIsA", 2),
        NativeId::ProcNew                  => NativeAbiSpec.new("Citrine_ProcNew", 3),
        NativeId::GCStats                  => NativeAbiSpec.new("Citrine_GCStats", 0),
        NativeId::PointerMallocAtomic      => NativeAbiSpec.new("Citrine_PointerMallocAtomic", 1),
        NativeId::PointerMallocBytes       => NativeAbiSpec.new("Citrine_PointerMalloc", 1),
        NativeId::UserPointerMallocAtomic  => NativeAbiSpec.new("Citrine_UserPointerMallocAtomic", 1),
        NativeId::UserPointerMallocBytes   => NativeAbiSpec.new("Citrine_UserPointerMalloc", 1),
        NativeId::PointerFree              => NativeAbiSpec.new("Citrine_PointerFree", 1),
        NativeId::ContextSet               => NativeAbiSpec.new("Citrine_ContextSet", 0),
        NativeId::ContextClear             => NativeAbiSpec.new("Citrine_ContextClear", 0),
        NativeId::MemoryStats              => NativeAbiSpec.new("Citrine_MemoryStats", 0),
        NativeId::GCEnable                 => NativeAbiSpec.new("Citrine_GCEnable", 0),
        NativeId::GCDisable                => NativeAbiSpec.new("Citrine_GCDisable", 0),
        NativeId::GCCycle                  => NativeAbiSpec.new("Citrine_GCCycle", 0),
        NativeId::StringStrip              => NativeAbiSpec.new("Citrine_StringStrip", 1),
        NativeId::StringDowncase           => NativeAbiSpec.new("Citrine_StringDowncase", 1),
        NativeId::StringUpcase             => NativeAbiSpec.new("Citrine_StringUpcase", 1),
        NativeId::StringIncludes           => NativeAbiSpec.new("Citrine_StringIncludes", 2),
        NativeId::RegexNew                 => NativeAbiSpec.new("Citrine_RegexNew", 1),
        NativeId::RegexMatch               => NativeAbiSpec.new("Citrine_RegexMatch", 2),
        NativeId::StringStartsWith         => NativeAbiSpec.new("Citrine_StringStartsWith", 2),
        NativeId::StringEndsWith           => NativeAbiSpec.new("Citrine_StringEndsWith", 2),
        NativeId::StringSplit              => NativeAbiSpec.new("Citrine_StringSplit", 2),
        NativeId::StringConcat             => NativeAbiSpec.new("Citrine_StringConcat", 2),
        NativeId::ToString                 => NativeAbiSpec.new("Citrine_ToString", 2),
        NativeId::StrBufBegin              => NativeAbiSpec.new("Citrine_StrBufBegin", 0),
        NativeId::StrBufAppendStr          => NativeAbiSpec.new("Citrine_StrBufAppendStr", 1),
        NativeId::StrBufAppendVal          => NativeAbiSpec.new("Citrine_StrBufAppendVal", 2),
        NativeId::StrBufFinishHeap         => NativeAbiSpec.new("Citrine_StrBufFinishHeap", 0),
        NativeId::StrBufFinishScratch      => NativeAbiSpec.new("Citrine_StrBufFinishScratch", 0),
        NativeId::StringSize               => NativeAbiSpec.new("Citrine_ArraySize", 1),
        NativeId::StringSlice              => NativeAbiSpec.new("Citrine_StringSlice", 3),
        NativeId::StringReplace            => NativeAbiSpec.new("Citrine_StringReplace", 3),
        NativeId::StringByteAt             => NativeAbiSpec.new("Citrine_StringByteAt", 2),
        NativeId::StringToI                => NativeAbiSpec.new("Citrine_StringToI", 1),
        NativeId::StringToF                => NativeAbiSpec.new("Citrine_StringToF", 1),
        NativeId::StringChomp              => NativeAbiSpec.new("Citrine_StringChomp", 1),
        NativeId::MathSin                  => NativeAbiSpec.new("Citrine_MathSin", 1),
        NativeId::MathCos                  => NativeAbiSpec.new("Citrine_MathCos", 1),
        NativeId::MathTan                  => NativeAbiSpec.new("Citrine_MathTan", 1),
        NativeId::MathAtan2                => NativeAbiSpec.new("Citrine_MathAtan2", 2),
        NativeId::MathPow                  => NativeAbiSpec.new("Citrine_MathPow", 2),
        NativeId::VU0BatchTransform        => NativeAbiSpec.new("Citrine_VU0BatchTransform", 2),
        NativeId::VU0BatchDot              => NativeAbiSpec.new("Citrine_VU0BatchDot", 2),
        NativeId::VU0VerletIntegrate       => NativeAbiSpec.new("Citrine_VU0VerletIntegrate", 6),
        NativeId::SpatialGridStep          => NativeAbiSpec.new("Citrine_SpatialGridStep", 3),
        NativeId::VU0Verlet3DIntegrate     => NativeAbiSpec.new("Citrine_VU0Verlet3DIntegrate", 6),
        NativeId::Verlet3DSolveConstraints => NativeAbiSpec.new("Citrine_Verlet3DSolveConstraints", 3),
        NativeId::VU0ParticleStep3D        => NativeAbiSpec.new("Citrine_VU0ParticleStep3D", 4),
        NativeId::GSFlushParticles3D       => NativeAbiSpec.new("Citrine_GSFlushParticles3D", 3),

        # Console Logging & Channels
        NativeId::Log               => NativeAbiSpec.new("debug_puts", 1),
        NativeId::DebugLog          => NativeAbiSpec.new("debug_puts", 1),
        NativeId::ChannelNew        => NativeAbiSpec.new("Citrine_ChannelNew", 1),
        NativeId::ChannelSend       => NativeAbiSpec.new("Citrine_ChannelSend", 2),
        NativeId::ChannelReceive    => NativeAbiSpec.new("Citrine_ChannelRecv", 1),
        NativeId::ChannelTryReceive => NativeAbiSpec.new("Citrine_ChannelTryRecv", 1),

        # Peripherals: FILEIO, MemCard, MBR/FAT32, USB HID/MSC, FireWire & SMAP TCP/IP
        NativeId::FsReadFile        => NativeAbiSpec.new("Citrine_FsReadFile", 1),
        NativeId::FsReadChunk       => NativeAbiSpec.new("Citrine_FsReadChunk", 4),
        NativeId::CdvdReadSectors   => NativeAbiSpec.new("Citrine_CdvdReadSectors", 3),
        NativeId::VfsControl        => NativeAbiSpec.new("Citrine_VfsControl", 3),
        NativeId::FsWriteFile       => NativeAbiSpec.new("Citrine_FsWriteFile", 3),
        NativeId::FsExists          => NativeAbiSpec.new("Citrine_FsExists", 1),
        NativeId::FsSize            => NativeAbiSpec.new("Citrine_FsSize", 1),
        NativeId::FsDelete          => NativeAbiSpec.new("Citrine_FsDelete", 1),
        NativeId::FsMkdir           => NativeAbiSpec.new("Citrine_FsMkdir", 1),
        NativeId::FsListDir         => NativeAbiSpec.new("Citrine_FsListDir", 1),
        NativeId::PeripheralProbe   => NativeAbiSpec.new("Citrine_PeripheralProbe", 1),
        NativeId::McGetInfo         => NativeAbiSpec.new("Citrine_McGetInfo", 2),
        NativeId::McFormat          => NativeAbiSpec.new("Citrine_McFormat", 1),
        NativeId::McWriteIconSys    => NativeAbiSpec.new("Citrine_McWriteIconSys", 3),
        NativeId::BlockReadSectors  => NativeAbiSpec.new("Citrine_BlockReadSectors", 4),
        NativeId::BlockWriteSectors => NativeAbiSpec.new("Citrine_BlockWriteSectors", 4),
        NativeId::Fat32Format       => NativeAbiSpec.new("Citrine_Fat32Format", 2),
        NativeId::Fat32FreeSpaceKB  => NativeAbiSpec.new("Citrine_Fat32FreeSpaceKB", 1),
        NativeId::UsbPollHid        => NativeAbiSpec.new("Citrine_UsbPollHid", 0),
        NativeId::UsbKeyQuery       => NativeAbiSpec.new("Citrine_UsbKeyQuery", 2),
        NativeId::UsbMouseQuery     => NativeAbiSpec.new("Citrine_UsbMouseQuery", 1),
        NativeId::EyeToyControl     => NativeAbiSpec.new("Citrine_EyeToyControl", 3),
        NativeId::EyeToyCapture     => NativeAbiSpec.new("Citrine_EyeToyCapture", 3),
        NativeId::NetMacString      => NativeAbiSpec.new("Citrine_NetMacString", 0),
        NativeId::NetConfigure      => NativeAbiSpec.new("Citrine_NetConfigure", 3),
        NativeId::NetGetIpString    => NativeAbiSpec.new("Citrine_NetGetIpString", 1),
        NativeId::UdpOpen           => NativeAbiSpec.new("Citrine_UdpOpen", 1),
        NativeId::UdpSendTo         => NativeAbiSpec.new("Citrine_UdpSendTo", 4),
        NativeId::UdpRecv           => NativeAbiSpec.new("Citrine_UdpRecv", 2),
        NativeId::TcpConnect        => NativeAbiSpec.new("Citrine_TcpConnect", 3),
        NativeId::TcpSend           => NativeAbiSpec.new("Citrine_TcpSend", 2),
        NativeId::TcpRecvOrClose    => NativeAbiSpec.new("Citrine_TcpRecvOrClose", 2),
      }

      ARG_REGS  = StaticArray[A0, A1, A2, A3]
      TEMP_REGS = StaticArray[T0, T1, T2, T3, T4]

      private def emit_c_abi_call(spec : NativeAbiSpec, dst : Int32, base : Int32, emitter : MipsEmitter)
        reg_args = Math.min(spec.argc, 4)
        reg_args.times do |i|
          load_vreg_nocache((base + i).to_u8, ARG_REGS[i], emitter)
        end
        if @overlay_mode && spec.stub == "Citrine_ProcNew"
          emitter.ori(A0, A0, MemoryMap::OVERLAY_FN_TAG_BIT.to_i32)
        end

        extra = spec.argc - 4
        if extra > 0
          stack_frame = extra <= 4 ? 32 : 48
          extra.times do |i|
            load_vreg_nocache((base + 4 + i).to_u8, TEMP_REGS[i], emitter)
          end
          emitter.addiu(SP, SP, -stack_frame)
          extra.times do |i|
            emitter.sw(TEMP_REGS[i], 16 + (i * 4), SP)
          end
          invalidate_vreg_cache!
          emitter.call(spec.stub)
          emitter.addiu(SP, SP, stack_frame)
        else
          invalidate_vreg_cache!
          emitter.call(spec.stub)
        end

        store_vreg(dst.to_u8, V0, emitter)
      end

      # Unified width-parameterized pointer read/write with null/ROM guard, 16B & interior-pointer heap UAF check,
      # byte-accurate heap chunk upper/lower bounds trap, and Tier-1 scratch escape promotion for 32-bit stores.
      private def emit_checked_pointer_op(
        is_store : Bool,
        shift : Int32,
        dst : Int32,
        base : Int32,
        fn_idx : Int32,
        pc : Int32,
        emitter : MipsEmitter,
        signed : Bool = false,
      )
        # `--release` fast path: direct unchecked R5900 hardware load/store instructions!
        if @release_mode
          known_idx = @bb_known_ints[(base + 1).to_u8]?
          imm_off = 0
          r_base = T0
          if known_idx && (known_idx << shift) >= -32768 && (known_idx << shift) <= 32760
            imm_off = known_idx << shift
            r_base = load_vreg_src(base.to_u8, emitter)
          elsif known_idx
            r_ptr0 = load_vreg_src(base.to_u8, emitter)
            emitter.li(T1, known_idx << shift)
            emitter.addu(T0, r_ptr0, T1)
          else
            r_ptr0 = load_vreg_src(base.to_u8, emitter)
            r_idx = load_vreg_src((base + 1).to_u8, emitter, pin: r_ptr0)
            if shift > 0
              emitter.sll(T1, r_idx, shift)
              emitter.addu(T0, r_ptr0, T1)
            else
              emitter.addu(T0, r_ptr0, r_idx)
            end
          end

          if is_store
            r_val = load_vreg_src((base + 2).to_u8, emitter, pin: r_base)
            case shift
            when 0 then emitter.sb(r_val, imm_off, r_base)
            when 1 then emitter.sh(r_val, imm_off, r_base)
            else        emitter.sw(r_val, imm_off, r_base)
            end
            if r_val == ZERO
              store_vreg_zero(dst.to_u8, emitter)
            else
              emitter.sw(r_val, (dst * 4), FP)
              @zero_vregs.delete(dst.to_u8)
              @bb_known_ints.delete(dst.to_u8)
              3.times { |j| @cached_vregs[j] = -1 if @cached_vregs[j] == dst }
            end
          else
            c_dst = prepare_vreg_write_reg(dst.to_u8)
            case shift
            when 0 then signed ? emitter.lb(c_dst, imm_off, r_base) : emitter.lbu(c_dst, imm_off, r_base)
            when 1 then signed ? emitter.lh(c_dst, imm_off, r_base) : emitter.lhu(c_dst, imm_off, r_base)
            else        emitter.lw(c_dst, imm_off, r_base)
            end
            emitter.sw(c_dst, (dst * 4), FP)
          end
          return
        end

        op_code = (is_store ? 8 : 0) | ((shift & 3) << 1) | (signed ? 1 : 0)
        @needed_ptr_check_stubs << op_code
        stub_lbl = ptr_check_stub_label(op_code)
        load_vreg_nocache(base.to_u8, T0, emitter)
        if is_store
          load_vreg_nocache((base + 1).to_u8, T1, emitter)
          emitter.jal(stub_lbl)
          load_vreg_nocache((base + 2).to_u8, T2, emitter)
        else
          emitter.jal(stub_lbl)
          load_vreg_nocache((base + 1).to_u8, T1, emitter)
        end
        invalidate_vreg_cache!
        store_vreg(dst.to_u8, V0, emitter)
      end

      private def ptr_check_stub_label(op_code : Int32) : String
        is_store = (op_code & 8) != 0
        shift = (op_code >> 1) & 3
        signed = (op_code & 1) != 0
        "citrine_chk_#{is_store ? "ps" : (signed ? "pgs" : "pg")}#{shift}"
      end

      # Shared out-of-line debug pointer supervisor (`T0 = ptr`, `T1 = idx`, `T2 = val` -> `V0 = result`).
      # Emitted once per active width/sign/mode instead of ~105 instructions per call site, cutting debug
      # `.text` footprint by ~3.7x on pointer-heavy titles while preserving full UAF/bounds/scratch checks.
      private def emit_checked_pointer_stub(op_code : Int32, emitter : MipsEmitter)
        lbl = ptr_check_stub_label(op_code)
        return if emitter.labels.has_key?(lbl)

        is_store = (op_code & 8) != 0
        shift = (op_code >> 1) & 3
        signed = (op_code & 1) != 0

        emitter.label(lbl)
        min_upper = is_store ? (MemoryMap::MIN_WRITABLE_PTR >> 16).to_i32 : (MemoryMap::MIN_VALID_READ_PTR >> 16).to_i32
        emitter.lui(T3, min_upper)
        emitter.sltu(T3, T0, T3)
        emitter.bnez(T3, "#{lbl}_oob")
        emitter.nop

        # Managed GC Heap supervision when T0 is inside [HEAP_BASE, HEAP_LIMIT) (0x00A00000..0x01C00000)
        emitter.lui(T3, (MemoryMap::HEAP_BASE >> 16).to_i32)
        emitter.sltu(T3, T0, T3)
        emitter.bnez(T3, "#{lbl}_access")
        emitter.nop
        emitter.lui(T3, (MemoryMap::HEAP_LIMIT >> 16).to_i32)
        emitter.sltu(T3, T0, T3)
        emitter.beqz(T3, "#{lbl}_access")
        emitter.nop

        emitter.andi(T3, T0, 0xF)
        emitter.bnez(T3, "#{lbl}_int_ptr")
        emitter.nop
        emitter.lw(T3, ObjectLayout::OFF_MAGIC, T0)
        emitter.li(T4, ObjectLayout::MAGIC_FREED)
        emitter.beq(T3, T4, "#{lbl}_uaf")
        emitter.nop
        emitter.li(T4, ObjectLayout::MAGIC_ALIVE)
        emitter.beq(T3, T4, "#{lbl}_chk_bounds")
        emitter.nop
        emitter.li(T4, ObjectLayout::MAGIC_MARKED)
        emitter.beq(T3, T4, "#{lbl}_chk_bounds")
        emitter.nop
        emitter.jump("#{lbl}_int_ptr")

        emitter.label("#{lbl}_chk_bounds")
        emitter.bltz(T1, "#{lbl}_bounds")
        emitter.nop
        if shift > 0
          emitter.srl(T4, T1, 31 - shift)
          emitter.bnez(T4, "#{lbl}_bounds")
          emitter.nop
          emitter.sll(T3, T1, shift)
        else
          emitter.move(T3, T1)
        end
        emitter.addiu(T3, T3, 1 << shift) # end_byte_offset
        emitter.lw(T8, ObjectLayout::OFF_FLAGS_TAG, T0)
        emitter.lui(T4, (ObjectLayout::FLAG_EXPLICIT_MALLOC >> 16).to_i32)
        emitter.and_(T4, T8, T4)
        emitter.beqz(T4, "#{lbl}_use_payload")
        emitter.nop
        emitter.lw(T4, ObjectLayout::OFF_AUX, T0) # exact user-requested byte bound
        emitter.jump("#{lbl}_cmp_bound")
        emitter.label("#{lbl}_use_payload")
        emitter.lw(T4, ObjectLayout::OFF_PAYLOAD_BYTES, T0)
        emitter.label("#{lbl}_cmp_bound")
        emitter.sltu(T4, T4, T3)
        emitter.bnez(T4, "#{lbl}_bounds")
        emitter.nop
        emitter.jump("#{lbl}_access")

        # Interior pointer inside Managed Heap: fast-check target word for 0xDEADDEAD poison,
        # walking backwards by 16B only on match so live buffers storing 0xDEADDEAD never false-positive!
        emitter.label("#{lbl}_int_ptr")
        emitter.addiu(T3, ZERO, -4)
        emitter.and_(T3, T0, T3)
        emitter.lw(T3, 0, T3)
        emitter.li(T4, MemoryMap::DEAD_PAYLOAD_POISON)
        emitter.bne(T3, T4, "#{lbl}_access")
        emitter.nop
        emitter.addiu(T3, ZERO, -16)
        emitter.and_(T3, T0, T3)
        emitter.lui(T8, (MemoryMap::HEAP_BASE >> 16).to_i32)
        emitter.ori(T8, T8, 16)
        emitter.label("#{lbl}_walk")
        emitter.sltu(T4, T3, T8)
        emitter.bnez(T4, "#{lbl}_access")
        emitter.nop
        emitter.lw(T4, ObjectLayout::OFF_MAGIC, T3)
        emitter.li(T9, ObjectLayout::MAGIC_FREED)
        emitter.beq(T4, T9, "#{lbl}_uaf")
        emitter.nop
        emitter.li(T9, ObjectLayout::MAGIC_ALIVE)
        emitter.beq(T4, T9, "#{lbl}_access")
        emitter.nop
        emitter.li(T9, ObjectLayout::MAGIC_MARKED)
        emitter.beq(T4, T9, "#{lbl}_access")
        emitter.nop
        emitter.addiu(T3, T3, -16)
        emitter.jump("#{lbl}_walk")

        emitter.label("#{lbl}_uaf")
        emitter.jump("Citrine_UafTrap")

        emitter.label("#{lbl}_bounds")
        emitter.jump("Citrine_BoundsTrap")

        emitter.label("#{lbl}_access")
        if is_store
          if shift == 2
            emitter.lui(T3, (MemoryMap::SCRATCH_LIMIT >> 16).to_i32)
            emitter.sltu(T4, T2, T3)
            emitter.beqz(T4, "#{lbl}_do_store")
            emitter.nop
            emitter.lui(T3, (MemoryMap::SCRATCH_BASE >> 16).to_i32)
            emitter.sltu(T4, T2, T3)
            emitter.bnez(T4, "#{lbl}_do_store")
            emitter.nop
            emitter.addiu(SP, SP, -16)
            emitter.sw(RA, 12, SP)
            emitter.sw(T0, 8, SP)
            emitter.sw(T1, 4, SP)
            emitter.move(A0, T2)
            emitter.call("Citrine_PromoteScratchIfNeeded")
            emitter.move(T2, V0)
            emitter.lw(T1, 4, SP)
            emitter.lw(T0, 8, SP)
            emitter.lw(RA, 12, SP)
            emitter.addiu(SP, SP, 16)
            emitter.label("#{lbl}_do_store")
          end
          emitter.sll(T1, T1, shift) if shift > 0
          emitter.addu(T0, T0, T1)
          case shift
          when 0 then emitter.sb(T2, 0, T0)
          when 1 then emitter.sh(T2, 0, T0)
          else        emitter.sw(T2, 0, T0)
          end
          emitter.jr(RA)
          emitter.move(V0, T2)
        else
          emitter.sll(T1, T1, shift) if shift > 0
          emitter.addu(T0, T0, T1)
          case shift
          when 0 then signed ? emitter.lb(V0, 0, T0) : emitter.lbu(V0, 0, T0)
          when 1 then signed ? emitter.lh(V0, 0, T0) : emitter.lhu(V0, 0, T0)
          else        emitter.lw(V0, 0, T0)
          end
          emitter.jr(RA)
          emitter.nop
        end

        emitter.label("#{lbl}_oob")
        emitter.jr(RA)
        emitter.move(V0, ZERO)
      end

      private def emit_special_native_call(
        nid : NativeId,
        dst : Int32,
        base : Int32,
        fn_idx : Int32,
        pc : Int32,
        emitter : MipsEmitter,
      ) : Bool
        case nid
        when NativeId::WindowOpen, NativeId::LoadModel
          emitter.ori(V0, ZERO, 1)
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::SetTargetFPS
          load_vreg(base.to_u8, T1, emitter)
          emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
          emitter.ori(T5, ZERO, 1)
          emitter.blez(T1, "stf_store_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.ori(T2, ZERO, 60)
          emitter.lw(T3, MemoryMap::SPRAM_VIDEO_MODE, T0)
          emitter.ori(T4, ZERO, 2)
          emitter.bne(T3, T4, "stf_hz_ok_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.ori(T2, ZERO, 50)
          emitter.label("stf_hz_ok_#{fn_idx}_#{pc}")
          emitter.srl(T3, T1, 1)
          emitter.addu(T2, T2, T3)
          emitter.divu(T2, T1)
          emitter.mflo(T5)
          emitter.bgtz(T5, "stf_min_ok_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.ori(T5, ZERO, 1)
          emitter.label("stf_min_ok_#{fn_idx}_#{pc}")
          emitter.sltiu(T4, T5, 11)
          emitter.bnez(T4, "stf_store_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.ori(T5, ZERO, 10)
          emitter.label("stf_store_#{fn_idx}_#{pc}")
          emitter.sw(T5, MemoryMap::SPRAM_TARGET_VBLANKS, T0)
          store_vreg(dst.to_u8, T1, emitter)
        when NativeId::GetFPS
          emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
          emitter.lw(T1, MemoryMap::SPRAM_LAST_FRAME_US, T0)
          emitter.blez(T1, "gfps_def_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.li(T2, 1_000_000)
          emitter.sltu(T3, T1, T2)
          emitter.beqz(T3, "gfps_def_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.srl(T3, T1, 1)
          emitter.addu(T2, T2, T3)
          emitter.divu(T2, T1)
          emitter.mflo(V0)
          emitter.jump("gfps_done_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.label("gfps_def_#{fn_idx}_#{pc}")
          emitter.ori(V0, ZERO, 60)
          emitter.lw(T3, MemoryMap::SPRAM_VIDEO_MODE, T0)
          emitter.ori(T4, ZERO, 2)
          emitter.bne(T3, T4, "gfps_done_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.ori(V0, ZERO, 50)
          emitter.label("gfps_done_#{fn_idx}_#{pc}")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::GetDeltaTime
          emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
          emitter.lw(T1, MemoryMap::SPRAM_LAST_FRAME_US, T0)
          emitter.blez(T1, "gdt_def_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.li(T2, 250_000)
          emitter.sltu(T3, T1, T2)
          emitter.beqz(T3, "gdt_def_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.mtc1(T1, F0)
          emitter.cvt_s_w(F0, F0)
          emitter.li(T2, 0x358637BD) # 1.0e-6_f32 (microseconds -> seconds)
          emitter.mtc1(T2, F1)
          emitter.mul_s(F0, F0, F1)
          emitter.mfc1(V0, F0)
          emitter.jump("gdt_done_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.label("gdt_def_#{fn_idx}_#{pc}")
          emitter.lui(V0, 0x3C88)
          emitter.ori(V0, V0, 0xA4C3) # 0.01668335_f32 (1.0 / 59.94006 Hz NTSC VSync)
          emitter.label("gdt_done_#{fn_idx}_#{pc}")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::DrawMesh, NativeId::UnloadModel,
             NativeId::DrawBillboard
          store_vreg_zero(dst.to_u8, emitter)
        when NativeId::AudioStopCDDA
          emitter.move(A0, ZERO)
          invalidate_vreg_cache!
          emitter.call("Citrine_StopSound")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::DrawCube
          emitter.addiu(A0, FP, (base * 4))
          invalidate_vreg_cache!
          emitter.call("Citrine_DrawCube")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::DrawCubeWires
          emitter.addiu(A0, FP, (base * 4))
          invalidate_vreg_cache!
          emitter.call("Citrine_DrawCubeWires")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::DrawModel
          emitter.addiu(A0, FP, (base * 4))
          invalidate_vreg_cache!
          emitter.call("Citrine_DrawModel")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::DrawModelEx
          emitter.addiu(A0, FP, (base * 4))
          invalidate_vreg_cache!
          emitter.call("Citrine_DrawModelEx")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::DrawTriangle3D
          emitter.addiu(A0, FP, (base * 4))
          invalidate_vreg_cache!
          emitter.call("Citrine_DrawTriangle3D")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::DrawTexture
          emitter.addiu(A0, FP, (base * 4))
          emitter.move(A1, ZERO)
          invalidate_vreg_cache!
          emitter.call("Citrine_DrawTexture")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::DrawTextureRec
          emitter.addiu(A0, FP, (base * 4))
          emitter.ori(A1, ZERO, 1)
          invalidate_vreg_cache!
          emitter.call("Citrine_DrawTexture")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::DrawTexturePro
          emitter.addiu(A0, FP, (base * 4))
          emitter.ori(A1, ZERO, 2)
          invalidate_vreg_cache!
          emitter.call("Citrine_DrawTexture")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::PointerGetI8
          emit_checked_pointer_op(false, 0, dst, base, fn_idx, pc, emitter, signed: true)
        when NativeId::PointerGetU8
          emit_checked_pointer_op(false, 0, dst, base, fn_idx, pc, emitter)
        when NativeId::PointerSetU8
          emit_checked_pointer_op(true, 0, dst, base, fn_idx, pc, emitter)
        when NativeId::PointerGetI16
          emit_checked_pointer_op(false, 1, dst, base, fn_idx, pc, emitter, signed: true)
        when NativeId::PointerGetU16
          emit_checked_pointer_op(false, 1, dst, base, fn_idx, pc, emitter)
        when NativeId::PointerSetU16
          emit_checked_pointer_op(true, 1, dst, base, fn_idx, pc, emitter)
        when NativeId::PointerGet
          emit_checked_pointer_op(false, 2, dst, base, fn_idx, pc, emitter)
        when NativeId::PointerSet
          emit_checked_pointer_op(true, 2, dst, base, fn_idx, pc, emitter)
        when NativeId::PointerMalloc
          load_vreg(base.to_u8, A0, emitter)
          emitter.sll(A0, A0, 2)
          invalidate_vreg_cache!
          emitter.call("Citrine_UserPointerMallocAtomic")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::PointerOffset
          load_vreg(base.to_u8, T0, emitter)
          load_vreg((base + 1).to_u8, T1, emitter)
          emitter.addu(V0, T0, T1)
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::PointerAddress, NativeId::PointerNew, NativeId::TypeAsCast
          load_vreg(base.to_u8, T0, emitter)
          store_vreg(dst.to_u8, T0, emitter)
        when NativeId::BoxNew
          load_vreg(base.to_u8, A0, emitter)
          invalidate_vreg_cache!
          emitter.call("Citrine_PromoteScratchIfNeeded")
          emitter.addiu(SP, SP, -16)
          emitter.sw(V0, 0, SP)
          emitter.ori(A0, ZERO, 16)
          emitter.call("Citrine_PointerMalloc")
          emitter.ori(T1, ZERO, TypeKind::Box.value.to_i32)
          emitter.sw(T1, ObjectLayout::OFF_FLAGS_TAG, V0)
          emitter.lw(T2, 0, SP)
          emitter.addiu(SP, SP, 16)
          emitter.sw(T2, 0, V0)
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::BoxUnbox
          load_vreg(base.to_u8, T0, emitter)
          emitter.beqz(T0, "box_unbox_null_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.lw(V0, 0, T0)
          emitter.jump("box_unbox_done_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.label("box_unbox_null_#{fn_idx}_#{pc}")
          emitter.move(V0, ZERO)
          emitter.label("box_unbox_done_#{fn_idx}_#{pc}")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::ExcPush
          rel = (dst << 8) | base
          landing_pc = pc + 1 + rel
          emitter.la(A0, "fn_#{fn_idx}_pc_#{landing_pc}")
          invalidate_vreg_cache!
          emitter.call("Citrine_ExcPush")
        when NativeId::ExcPop
          invalidate_vreg_cache!
          emitter.call("Citrine_ExcPop")
          store_vreg_zero(dst.to_u8, emitter)
        when NativeId::ExcRaise
          load_vreg(base.to_u8, A0, emitter)
          invalidate_vreg_cache!
          emitter.call("Citrine_ExcRaise")
        when NativeId::ExcGetCurrent
          emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
          emitter.lw(V0, MemoryMap::SPRAM_CURRENT_EXC, T0)
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::ProcCall
          caller_regs = (fn_idx >= 0 && fn_idx < @fns.size) ? Math.max(@fns[fn_idx].num_regs.to_i32, 1) : 64
          caller_bytes = ((caller_regs * 4) + 15) & ~15
          load_vreg(base.to_u8, A0, emitter)
          emitter.addiu(A1, FP, (base + 2) * 4)
          load_vreg((base + 1).to_u8, A2, emitter)
          emitter.li(A3, caller_bytes)
          invalidate_vreg_cache!
          emitter.call("Citrine_ProcCall")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::Sleep
          load_vreg(base.to_u8, T4, emitter)
          invalidate_vreg_cache!
          emitter.bgtz(T4, "sleep_start_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.ori(T4, ZERO, 1)
          emitter.label("sleep_start_#{fn_idx}_#{pc}")
          emitter.label("sleep_loop_#{fn_idx}_#{pc}")
          emitter.vsync_wait("slp_#{fn_idx}_#{pc}")
          emitter.addiu(T4, T4, -1)
          emitter.bgtz(T4, "sleep_loop_#{fn_idx}_#{pc}")
          emitter.nop
          store_vreg_zero(dst.to_u8, emitter)
        when NativeId::FiberId
          emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
          emitter.lw(V0, MemoryMap::SPRAM_CURRENT_FIBER, T0)
          emitter.addiu(V0, V0, 1)
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::FiberAlive
          load_vreg(base.to_u8, T1, emitter)
          emitter.addiu(T1, T1, -1)
          emitter.ori(T2, ZERO, MemoryMap::MAX_FIBERS)
          emitter.sltu(T3, T1, T2)
          emitter.beqz(T3, "fib_alive_no_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.lui(T0, MemoryMap::SPRAM_UPPER16)
          emitter.sll(T1, T1, 5)
          emitter.ori(T0, T0, MemoryMap::SPRAM_FIBER_TABLE)
          emitter.addu(T0, T0, T1)
          emitter.lw(T2, 0, T0)
          emitter.sltu(V0, ZERO, T2)
          emitter.jump("fib_alive_done_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.label("fib_alive_no_#{fn_idx}_#{pc}")
          emitter.move(V0, ZERO)
          emitter.label("fib_alive_done_#{fn_idx}_#{pc}")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::ChannelCount
          load_vreg(base.to_u8, T0, emitter)
          emitter.beqz(T0, "ch_cnt_zero_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.lw(V0, 8, T0)
          emitter.jump("ch_cnt_done_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.label("ch_cnt_zero_#{fn_idx}_#{pc}")
          emitter.move(V0, ZERO)
          emitter.label("ch_cnt_done_#{fn_idx}_#{pc}")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::ChannelCapacity
          load_vreg(base.to_u8, T0, emitter)
          emitter.beqz(T0, "ch_cap_zero_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.lw(V0, 12, T0)
          emitter.jump("ch_cap_done_#{fn_idx}_#{pc}")
          emitter.nop
          emitter.label("ch_cap_zero_#{fn_idx}_#{pc}")
          emitter.move(V0, ZERO)
          emitter.label("ch_cap_done_#{fn_idx}_#{pc}")
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::Panic
          load_vreg(base.to_u8, A0, emitter)
          emitter.call("citrine_vm_panic")
        when NativeId::CpuCycleCount
          emitter.emit((0x10_u32 << 26) | (2_u32 << 16) | (9_u32 << 11))
          store_vreg(dst.to_u8, V0, emitter)
        when NativeId::CAbiDispatch
          emit_c_abi_dispatch_native(dst, base, fn_idx, pc, emitter)
        else
          return false
        end
        true
      end
    end
  end
end
