require "compiler/crystal/syntax"
require "./types"
require "../opcode"
require "../register_alloc"

module Citrine
  class BytecodeCompiler
    private def compile_string_interpolation(
      node : Crystal::StringInterpolation,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
      scratch_ok : Bool = false,
    ) : UInt8
      if node.expressions.empty?
        dest = allocator.alloc_temp
        str_idx = add_string("")
        const_idx = add_constant(ConstValue.new(ConstType::String, int_val: str_idx, str_val: ""))
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, const_idx.to_u16)
        return dest
      end

      # Stage 1: Evaluate all piece inputs BEFORE StrBufBegin so any nested calls or
      # nested interpolations complete without re-entrancy on SPRAM_STRBUF_BASE!
      prepared = Array(Tuple(UInt8, Int32)).new(node.expressions.size)
      node.expressions.each do |piece|
        prepared << prepare_strbuf_piece(piece, allocator, instructions, fn, scratch_ok)
      end

      # Stage 2: Single-pass contiguous Tier-1 Scratch build (0 intermediate heap allocs!)
      dest = allocator.alloc_temp
      instructions << Instruction.new(Instruction.call_native_raw(dest, 0_u8, NativeId::StrBufBegin))

      prepared.each do |(p_reg, hint)|
        if hint < 0
          instructions << Instruction.new(Instruction.call_native_raw(dest, p_reg, NativeId::StrBufAppendStr))
        else
          seq_base = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, p_reg, 0_u8)
          instructions << Instruction.encode_load_int((seq_base + 1).to_u8, hint.to_u16)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::StrBufAppendVal))
          allocator.free_temp(seq_base)
          allocator.free_temp((seq_base + 1).to_u8)
        end
        allocator.free_temp(p_reg)
      end

      finish_op = scratch_ok ? NativeId::StrBufFinishScratch : NativeId::StrBufFinishHeap
      instructions << Instruction.new(Instruction.call_native_raw(dest, 0_u8, finish_op))
      dest
    end

    # Compiles a non-escaping text argument (e.g. for DrawText, Log, DebugLog, Draw2D.text, UI widgets)
    # so per-frame StringInterpolation and scalar `#to_s` stay in Tier-1 Scratch (0 Heap bytes!).
    private def compile_non_escaping_text_arg(
      arg : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      if arg.is_a?(Crystal::StringInterpolation)
        return compile_string_interpolation(arg, allocator, instructions, fn, scratch_ok: true)
      elsif arg.is_a?(Crystal::Call) && arg.name == "to_s" && arg.args.empty? && (recv = arg.obj) && !user_type_defines_method?(recv, "to_s")
        p_reg, hint = prepare_strbuf_piece(recv, allocator, instructions, fn, scratch_ok: true)
        return p_reg if hint < 0
        dest = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(dest, 0_u8, NativeId::StrBufBegin))
        seq_base = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, p_reg, 0_u8)
        instructions << Instruction.encode_load_int((seq_base + 1).to_u8, hint.to_u16)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::StrBufAppendVal))
        allocator.free_temp(seq_base)
        allocator.free_temp((seq_base + 1).to_u8)
        allocator.free_temp(p_reg)
        instructions << Instruction.new(Instruction.call_native_raw(dest, 0_u8, NativeId::StrBufFinishScratch))
        return dest
      end
      compile_node(arg, allocator, instructions, fn)
    end

    private def compile_interpolated_piece(
      piece : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      p_reg, hint = prepare_strbuf_piece(piece, allocator, instructions, fn, scratch_ok: false)
      return p_reg if hint < 0
      dest = allocator.alloc_temp
      instructions << Instruction.new(Instruction.call_native_raw(dest, 0_u8, NativeId::StrBufBegin))
      seq_base = allocator.alloc_contiguous(2)
      instructions << Instruction.encode_abc(Opcode::Move, seq_base, p_reg, 0_u8)
      instructions << Instruction.encode_load_int((seq_base + 1).to_u8, hint.to_u16)
      instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::StrBufAppendVal))
      allocator.free_temp(seq_base)
      allocator.free_temp((seq_base + 1).to_u8)
      allocator.free_temp(p_reg)
      instructions << Instruction.new(Instruction.call_native_raw(dest, 0_u8, NativeId::StrBufFinishHeap))
      dest
    end

    # Returns {reg, hint} where hint == -1 means `reg` is already a String pointer,
    # and hint in 0..6 formats `reg` directly into StrBuf without allocating on the Heap!
    private def prepare_strbuf_piece(
      piece : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
      scratch_ok : Bool = false,
    ) : Tuple(UInt8, Int32)
      case piece
      when Crystal::StringLiteral
        dest = allocator.alloc_temp
        str_idx = add_string(piece.value)
        const_idx = add_constant(ConstValue.new(ConstType::String, int_val: str_idx, str_val: piece.value))
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, const_idx.to_u16)
        {dest, -1}
      when Crystal::NumberLiteral
        dest = allocator.alloc_temp
        str_idx = add_string(piece.value)
        const_idx = add_constant(ConstValue.new(ConstType::String, int_val: str_idx, str_val: piece.value))
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, const_idx.to_u16)
        {dest, -1}
      when Crystal::BoolLiteral
        val_s = piece.value ? "true" : "false"
        dest = allocator.alloc_temp
        str_idx = add_string(val_s)
        const_idx = add_constant(ConstValue.new(ConstType::String, int_val: str_idx, str_val: val_s))
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, const_idx.to_u16)
        {dest, -1}
      when Crystal::CharLiteral
        s = piece.value.to_s
        dest = allocator.alloc_temp
        str_idx = add_string(s)
        const_idx = add_constant(ConstValue.new(ConstType::String, int_val: str_idx, str_val: s))
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, const_idx.to_u16)
        {dest, -1}
      when Crystal::StringInterpolation
        {compile_string_interpolation(piece, allocator, instructions, fn, scratch_ok: scratch_ok), -1}
      else
        if user_type_defines_method?(piece, "to_s")
          return {compile_node(Crystal::Call.new(piece, "to_s"), allocator, instructions, fn), -1}
        end
        piece_type = infer_expr_type(piece)
        if is_string_type?(piece_type)
          {compile_node(piece, allocator, instructions, fn), -1}
        elsif piece_type == "Char"
          {compile_node(piece, allocator, instructions, fn), 6}
        elsif is_nilable_int_type?(piece_type)
          {compile_node(piece, allocator, instructions, fn), 5}
        else
          hint = if is_bool_type?(piece_type)
                   2
                 elsif is_float_type?(piece_type)
                   1
                 elsif piece_type == "Nil"
                   3
                 elsif piece_type.nil? || piece_type == "Object"
                   4
                 else
                   0
                 end
          {compile_node(piece, allocator, instructions, fn), hint}
        end
      end
    end

    private def emit_nilable_int_to_string(val_reg : UInt8, allocator : RegisterAllocator, instructions : Array(Instruction)) : UInt8
      dest = allocator.alloc_temp
      sent_r = allocator.alloc_temp
      is_nil_r = allocator.alloc_temp
      instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, sent_r, 0x8000_u16)
      instructions << Instruction.encode_cmp(CompareSubOp::Eq, is_nil_r, val_reg, sent_r)
      allocator.free_temp(sent_r)
      j_not_nil = instructions.size
      instructions << Instruction.encode_jump_if_false(is_nil_r, 0_i16)
      s_idx = add_string("")
      c_idx = add_constant(ConstValue.new(ConstType::String, int_val: s_idx, str_val: ""))
      instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, c_idx.to_u16)
      j_done = instructions.size
      instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
      instructions[j_not_nil] = Instruction.encode_jump_if_false(is_nil_r, (instructions.size - j_not_nil - 1).to_i16)
      allocator.free_temp(is_nil_r)
      s_reg = emit_to_string(val_reg, 0_u16, allocator, instructions)
      instructions << Instruction.encode_abc(Opcode::Move, dest, s_reg, 0_u8)
      allocator.free_temp(s_reg)
      instructions[j_done] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - j_done - 1).to_i16)
      dest
    end

    private def emit_char_to_string(char_reg : UInt8, allocator : RegisterAllocator, instructions : Array(Instruction)) : UInt8
      dest = allocator.alloc_temp
      io_reg = allocator.alloc_temp
      cap_reg = allocator.alloc_temp
      instructions << Instruction.encode_load_int(cap_reg, 4_u16)
      instructions << Instruction.new(Instruction.call_native_raw(io_reg, cap_reg, NativeId::MemoryIONew))
      allocator.free_temp(cap_reg)

      seq_base = allocator.alloc_contiguous(2)
      instructions << Instruction.encode_abc(Opcode::Move, seq_base, io_reg, 0_u8)
      instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, char_reg, 0_u8)
      dummy = allocator.alloc_temp
      instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_base, NativeId::MemoryIOWriteByte))
      allocator.free_temp(dummy)
      allocator.free_temp(seq_base)
      allocator.free_temp((seq_base + 1).to_u8)

      instructions << Instruction.new(Instruction.call_native_raw(dest, io_reg, NativeId::MemoryIOToS))
      free_dummy = allocator.alloc_temp
      instructions << Instruction.new(Instruction.call_native_raw(free_dummy, io_reg, NativeId::PointerFree))
      allocator.free_temp(free_dummy)
      allocator.free_temp(io_reg)
      allocator.free_temp(char_reg)
      dest
    end

    private def emit_to_string(val_reg : UInt8, hint : UInt16, allocator : RegisterAllocator, instructions : Array(Instruction)) : UInt8
      dest = allocator.alloc_temp
      seq_base = allocator.alloc_contiguous(2)
      instructions << Instruction.encode_abc(Opcode::Move, seq_base, val_reg, 0_u8)
      instructions << Instruction.encode_load_int((seq_base + 1).to_u8, hint)
      instr_val = Instruction.call_native_raw(dest, seq_base, NativeId::ToString)
      instructions << Instruction.new(instr_val)
      allocator.free_temp(val_reg)
      allocator.free_temp(seq_base)
      allocator.free_temp((seq_base + 1).to_u8)
      dest
    end

    private def map_native_call(name : String, is_gl : Bool = false) : NativeId?
      if is_gl
        case name
        when "begin"                          then return NativeId::GLBegin
        when "end"                            then return NativeId::GLEnd
        when "vertex", "vertex3f", "vertex2f" then return NativeId::GLVertex
        when "color", "color4f", "color3f"    then return NativeId::GLColor
        when "tex_coord"                      then return NativeId::GLTexCoord
        when "push_matrix"                    then return NativeId::GLPushMatrix
        when "pop_matrix"                     then return NativeId::GLPopMatrix
        when "translate"                      then return NativeId::GLTranslate
        when "rotate"                         then return NativeId::GLRotate
        when "scale"                          then return NativeId::GLScale
        when "load_identity"                  then return NativeId::GLLoadIdentity
        when "state_control"                  then return NativeId::GLStateControl
        end
      end

      case name
      when "init_window"                                                                                                  then NativeId::InitWindow
      when "close_window"                                                                                                 then NativeId::CloseWindow
      when "window_open?"                                                                                                 then NativeId::WindowOpen
      when "set_target_fps"                                                                                               then NativeId::SetTargetFPS
      when "get_fps"                                                                                                      then NativeId::GetFPS
      when "get_delta_time"                                                                                               then NativeId::GetDeltaTime
      when "set_video_mode", "video_mode="                                                                                then NativeId::SetVideoMode
      when "get_video_mode", "video_mode"                                                                                 then NativeId::GetVideoMode
      when "begin_drawing"                                                                                                then NativeId::BeginDrawing
      when "end_drawing"                                                                                                  then NativeId::EndDrawing
      when "clear_background"                                                                                             then NativeId::ClearBackground
      when "draw_rectangle"                                                                                               then NativeId::DrawRectangle
      when "draw_circle"                                                                                                  then NativeId::DrawCircle
      when "draw_line"                                                                                                    then NativeId::DrawLine
      when "draw_triangle"                                                                                                then NativeId::DrawTriangle
      when "draw_quad"                                                                                                    then NativeId::DrawQuad
      when "draw_rectangle_rotated"                                                                                       then NativeId::DrawRectangleRotated
      when "draw_rounded_rectangle"                                                                                       then NativeId::DrawRoundedRectangle
      when "draw_text_rotated"                                                                                            then NativeId::DrawTextRotated
      when "gl_begin"                                                                                                     then NativeId::GLBegin
      when "gl_end"                                                                                                       then NativeId::GLEnd
      when "gl_vertex"                                                                                                    then NativeId::GLVertex
      when "gl_color"                                                                                                     then NativeId::GLColor
      when "gl_tex_coord"                                                                                                 then NativeId::GLTexCoord
      when "gl_push_matrix"                                                                                               then NativeId::GLPushMatrix
      when "gl_pop_matrix"                                                                                                then NativeId::GLPopMatrix
      when "gl_translate"                                                                                                 then NativeId::GLTranslate
      when "gl_rotate"                                                                                                    then NativeId::GLRotate
      when "gl_scale"                                                                                                     then NativeId::GLScale
      when "gl_load_identity"                                                                                             then NativeId::GLLoadIdentity
      when "gl_state_control"                                                                                             then NativeId::GLStateControl
      when "draw_text"                                                                                                    then NativeId::DrawText
      when "load_texture"                                                                                                 then NativeId::LoadTexture
      when "unload_texture"                                                                                               then NativeId::UnloadTexture
      when "upload_texture_raw"                                                                                           then NativeId::UploadTextureRaw
      when "update_texture_raw"                                                                                           then NativeId::UpdateTextureRaw
      when "texture_query"                                                                                                then NativeId::TextureQuery
      when "draw_texture", "texture"                                                                                      then NativeId::DrawTexture
      when "draw_texture_rec"                                                                                             then NativeId::DrawTextureRec
      when "draw_texture_pro"                                                                                             then NativeId::DrawTexturePro
      when "load_palette"                                                                                                 then NativeId::LoadPalette
      when "set_palette"                                                                                                  then NativeId::SetPalette
      when "begin_mode_3d"                                                                                                then NativeId::BeginMode3D
      when "end_mode_3d"                                                                                                  then NativeId::EndMode3D
      when "draw_cube"                                                                                                    then NativeId::DrawCube
      when "draw_cube_wires"                                                                                              then NativeId::DrawCubeWires
      when "draw_grid"                                                                                                    then NativeId::DrawGrid
      when "draw_mesh"                                                                                                    then NativeId::DrawMesh
      when "load_model_handle"                                                                                            then NativeId::LoadModel
      when "draw_model", "draw_model_native"                                                                              then NativeId::DrawModel
      when "draw_model_ex", "draw_model_ex_native"                                                                        then NativeId::DrawModelEx
      when "unload_model_handle"                                                                                          then NativeId::UnloadModel
      when "draw_triangle_3d", "draw_triangle_3d_native"                                                                  then NativeId::DrawTriangle3D
      when "draw_billboard", "draw_billboard_native"                                                                      then NativeId::DrawBillboard
      when "button_down?"                                                                                                 then NativeId::ButtonDown
      when "button_pressed?"                                                                                              then NativeId::ButtonPressed
      when "button_released?"                                                                                             then NativeId::ButtonReleased
      when "get_analog"                                                                                                   then NativeId::GetAnalog
      when "set_rumble"                                                                                                   then NativeId::SetRumble
      when "action_pressed?", "is_pressed?", "is_action_just_pressed"                                                     then NativeId::ActionPressed
      when "action_down?", "is_down?", "is_action_pressed"                                                                then NativeId::ActionDown
      when "action_released?", "is_released?", "is_action_just_released"                                                  then NativeId::ActionReleased
      when "add_action"                                                                                                   then NativeId::ActionRegister
      when "load_sound"                                                                                                   then NativeId::LoadSound
      when "play_sound"                                                                                                   then NativeId::PlaySound
      when "stop_sound"                                                                                                   then NativeId::StopSound
      when "unload_sound"                                                                                                 then NativeId::AudioUnloadSound
      when "spu_upload_raw"                                                                                               then NativeId::SpuUploadRaw
      when "spu_voice_control"                                                                                            then NativeId::SpuVoiceControl
      when "spu_stereo_ring"                                                                                              then NativeId::SpuStereoRing
      when "video_decode_cvf2"                                                                                            then NativeId::VideoDecodeCvf2
      when "read_file_sectors"                                                                                            then NativeId::ReadFileSectors
      when "play_lba_stream"                                                                                              then NativeId::AudioPlayLbaStream
      when "vfs_control"                                                                                                  then NativeId::VfsControl
      when "cdvd_read_sectors"                                                                                            then NativeId::CdvdReadSectors
      when "fs_size"                                                                                                      then NativeId::FsSize
      when "fs_read_chunk"                                                                                                then NativeId::FsReadChunk
      when "free_memory", "get_free_memory"                                                                               then NativeId::AudioGetFreeMemory
      when "compute_dispatch", "dispatch"                                                                                 then NativeId::ComputeDispatch
      when "compute_sync", "sync"                                                                                         then NativeId::ComputeSync
      when "debug_overlay="                                                                                               then NativeId::SetDebugOverlay
      when "log", "puts", "print", "println", "printf"                                                                    then NativeId::Log
      when "debug_puts", "debug_log"                                                                                      then NativeId::DebugLog
      when "sleep"                                                                                                        then NativeId::Sleep
      when "fiber_id"                                                                                                     then NativeId::FiberId
      when "fiber_alive?"                                                                                                 then NativeId::FiberAlive
      when "channel_new"                                                                                                  then NativeId::ChannelNew
      when "channel_send"                                                                                                 then NativeId::ChannelSend
      when "channel_receive"                                                                                              then NativeId::ChannelReceive
      when "channel_try_receive"                                                                                          then NativeId::ChannelTryReceive
      when "channel_count"                                                                                                then NativeId::ChannelCount
      when "channel_capacity"                                                                                             then NativeId::ChannelCapacity
      when "load_video"                                                                                                   then NativeId::LoadVideo
      when "play_video"                                                                                                   then NativeId::PlayVideo
      when "draw_video_frame"                                                                                             then NativeId::DrawVideoFrame
      when "video_finished?"                                                                                              then NativeId::VideoFinished
      when "pause_video"                                                                                                  then NativeId::PauseVideo
      when "stop_video"                                                                                                   then NativeId::StopVideo
      when "panic"                                                                                                        then NativeId::Panic
      when "batch_transform_points", "vu0_batch_transform"                                                                then NativeId::VU0BatchTransform
      when "batch_dot_product", "vu0_batch_dot"                                                                           then NativeId::VU0BatchDot
      when "verlet_integrate_soa", "vu0_verlet_integrate"                                                                 then NativeId::VU0VerletIntegrate
      when "spatial_grid_step", "vu0_spatial_grid_step"                                                                   then NativeId::SpatialGridStep
      when "verlet_3d_integrate", "vu0_verlet_3d_integrate"                                                               then NativeId::VU0Verlet3DIntegrate
      when "verlet_3d_solve_constraints", "vu0_verlet_3d_constraints"                                                     then NativeId::Verlet3DSolveConstraints
      when "particle_step_3d", "vu0_particle_step_3d"                                                                     then NativeId::VU0ParticleStep3D
      when "flush_particles_3d", "gs_flush_particles_3d"                                                                  then NativeId::GSFlushParticles3D
      when "set_blend_mode"                                                                                               then NativeId::SetBlendMode
      when "clear_depth_buffer"                                                                                           then NativeId::ClearDepthBuffer
      when "draw_batch_3d", "gs_draw_batch_3d"                                                                            then NativeId::GSDrawBatch3D
      when "draw_tex_batch_3d", "gs_draw_tex_batch_3d"                                                                    then NativeId::GSDrawTexBatch3D
      when "overlay_load"                                                                                                 then NativeId::OverlayLoad
      when "overlay_unload"                                                                                               then NativeId::OverlayUnload
      when "overlay_call"                                                                                                 then NativeId::OverlayCall
      when "play_cdda_track", "play_cdda", "play_stream", "play_music"                                                    then NativeId::AudioPlayCDDA
      when "stop_cdda", "stop_stream", "stop_music"                                                                       then NativeId::AudioStopCDDA
      when "pause_stream", "pause_music"                                                                                  then NativeId::AudioPauseStream
      when "resume_stream", "resume_music"                                                                                then NativeId::AudioResumeStream
      when "cdda_status", "get_cdda_status", "stream_status", "music_status", "music_playing?"                            then NativeId::AudioGetCDDAStatus
      when "set_volume", "set_audio_volume", "set_cdda_volume", "set_stream_volume", "set_music_volume", "master_volume=" then NativeId::AudioSetVolume
      when "seek_stream", "stream_seek", "seek_music"                                                                     then NativeId::AudioSeekStream
      when "cpu_cycles", "cycles", "get_cycles", "cpu_cycle_count"                                                        then NativeId::CpuCycleCount
      when "rtc_seed"                                                                                                     then NativeId::RtcSeed
      when "cdvd_seek_entropy", "seek_entropy"                                                                            then NativeId::CdvdSeekEntropy
      else                                                                                                                     nil
      end
    end

    private def is_enum_type_name?(name : String) : Bool
      return true if ["Button", "Citrine::Button", "Port", "Citrine::Port", "GLMode", "Citrine::GL::Mode"].includes?(name)
      return true if @enums.has_key?(name)
      short = name.split("::").last
      @enums.has_key?(short) || @enums.keys.any? { |k| k.ends_with?("::#{name}") || k.ends_with?("::#{short}") }
    end

    private def resolve_type_id(type_name : String) : UInt32?
      clean = type_name.split("(").first.strip
      clean = clean[2..-1] if clean.starts_with?("::")
      if clean.includes?("::")
        prefix = clean.split("::")[0...-1].join("::")
        if ["Color", "Citrine::Color", "GL", "Citrine::GL", "Float32", "Float64", "Int32", "UInt32", "UInt16", "UInt8"].includes?(prefix) || is_enum_type_name?(prefix)
          return nil
        end
      end
      case clean
      when "Nil"                                                                                             then TypeKind::Nil.value
      when "Bool"                                                                                            then TypeKind::Bool.value
      when "Int", "Int8", "Int16", "Int32", "Int64", "UInt8", "UInt16", "UInt32", "UInt64", "Char", "Number" then TypeKind::Int32.value
      when "Float", "Float32", "Float64"                                                                     then TypeKind::Float32.value
      when "String", "Symbol"                                                                                then TypeKind::String.value
      when "Array", "Tuple", "Range"                                                                         then TypeKind::Array.value
      when "StaticArray"                                                                                     then TypeKind::StaticArray.value
      when "Pointer"                                                                                         then TypeKind::Pointer.value
      when "Box"                                                                                             then TypeKind::Box.value
      when "Vector2"                                                                                         then TypeKind::Vector2.value
      when "Regex"                                                                                           then TypeKind::Regex.value
      when "Channel"                                                                                         then TypeKind::Channel.value
      when "Hash", "NamedTuple"                                                                              then TypeKind::Hash.value
      when "Proc"                                                                                            then TypeKind::Proc.value
      when "Slice", "Bytes"                                                                                  then TypeKind::Slice.value
      else
        if cls = @classes[clean]?
          cls.class_id
        elsif mod = @modules[clean]?
          mod.module_id
        elsif is_enum_type_name?(clean)
          TypeKind::Int32.value
        else
          short = clean.split("::").last
          if cls = @classes[short]?
            cls.class_id
          elsif mod = @modules[short]?
            mod.module_id
          else
            nil
          end
        end
      end
    end

    # Recursively evaluates compile-time constant AST expressions (literals, nested paths,
    # parenthesized expressions, unary/binary arithmetic & bitwise ops, and Color.new).
    private def eval_constant_ast(ast_node : Crystal::ASTNode, depth : Int32 = 0) : ConstValue?
      return nil if depth > 16
      case ast_node
      when Crystal::NumberLiteral
        clean_str = ast_node.value.gsub("_", "")
        if clean_str.includes?(".") || ast_node.kind == :f32 || ast_node.kind == :f64
          ConstValue.new(ConstType::Float32, float_val: clean_str.to_f32)
        elsif clean_str.starts_with?("0x") || clean_str.starts_with?("0X")
          val_u64 = clean_str[2..-1].to_u64?(16) || 0_u64
          ConstValue.new(ConstType::Int32, int_val: val_u64.to_i32!, uint_val: val_u64.to_u32!)
        elsif clean_str.starts_with?("-")
          val_i64 = clean_str.to_i64? || 0_i64
          ConstValue.new(ConstType::Int32, int_val: val_i64.to_i32!, uint_val: val_i64.to_u32!)
        else
          val_u64 = clean_str.to_u64? || 0_u64
          ConstValue.new(ConstType::Int32, int_val: val_u64.to_i32!, uint_val: val_u64.to_u32!)
        end
      when Crystal::StringLiteral
        ConstValue.new(ConstType::String, str_val: ast_node.value)
      when Crystal::BoolLiteral
        ConstValue.new(ConstType::Bool, int_val: ast_node.value ? 1 : 0)
      when Crystal::Path
        resolve_constant_path(ast_node)
      when Crystal::Expressions
        return eval_constant_ast(ast_node.expressions.first, depth + 1) if ast_node.expressions.size == 1
        nil
      when Crystal::Call
        if ast_node.name == "new" && ast_node.obj.to_s.ends_with?("Color")
          parse_u8 = ->(n : Crystal::ASTNode?) : UInt8 {
            if n && (cv = eval_constant_ast(n, depth + 1)) && cv.type == ConstType::Int32
              (cv.int_val & 0xFF).to_u8
            else
              0_u8
            end
          }
          r = parse_u8.call(ast_node.args[0]?)
          g = parse_u8.call(ast_node.args[1]?)
          b = parse_u8.call(ast_node.args[2]?)
          a = ast_node.args.size >= 4 ? parse_u8.call(ast_node.args[3]?) : 255_u8
          return ConstValue.new(ConstType::Color, uint_val: ColorVal.new(r, g, b, a).to_u32)
        end

        obj = ast_node.obj
        return nil unless obj
        lhs = eval_constant_ast(obj, depth + 1)
        return nil unless lhs

        # Unary operators: -x, +x, ~x
        if ast_node.args.empty?
          case ast_node.name
          when "-"
            if lhs.type == ConstType::Float32
              return ConstValue.new(ConstType::Float32, float_val: -lhs.float_val)
            elsif lhs.type == ConstType::Int32
              nv = -lhs.int_val
              return ConstValue.new(ConstType::Int32, int_val: nv, uint_val: nv.to_u32!)
            end
          when "+"
            return lhs
          when "~"
            if lhs.type == ConstType::Int32
              nv = ~lhs.int_val
              return ConstValue.new(ConstType::Int32, int_val: nv, uint_val: nv.to_u32!)
            end
          when "to_f32", "to_f"
            fv = lhs.type == ConstType::Float32 ? lhs.float_val : lhs.int_val.to_f32
            return ConstValue.new(ConstType::Float32, float_val: fv)
          when "to_i32", "to_i"
            iv = lhs.type == ConstType::Float32 ? lhs.float_val.to_i32 : lhs.int_val
            return ConstValue.new(ConstType::Int32, int_val: iv, uint_val: iv.to_u32!)
          end
          return nil
        end

        # Binary arithmetic & bitwise operators
        return nil unless ast_node.args.size == 1
        rhs = eval_constant_ast(ast_node.args[0], depth + 1)
        return nil unless rhs

        is_flt = (lhs.type == ConstType::Float32 || rhs.type == ConstType::Float32)
        if is_flt
          lf = lhs.type == ConstType::Float32 ? lhs.float_val : lhs.int_val.to_f32
          rf = rhs.type == ConstType::Float32 ? rhs.float_val : rhs.int_val.to_f32
          res_f = case ast_node.name
                  when "+" then lf + rf
                  when "-" then lf - rf
                  when "*" then lf * rf
                  when "/" then rf != 0.0_f32 ? (lf / rf) : 0.0_f32
                  else          return nil
                  end
          return ConstValue.new(ConstType::Float32, float_val: res_f)
        elsif lhs.type == ConstType::Int32 && rhs.type == ConstType::Int32
          li = lhs.int_val
          ri = rhs.int_val
          res_i = case ast_node.name
                  when "+"  then li &+ ri
                  when "-"  then li &- ri
                  when "*"  then li &* ri
                  when "//" then ri != 0 ? (li // ri) : 0
                  when "/"  then return ConstValue.new(ConstType::Float32, float_val: ri != 0 ? (li.to_f32 / ri.to_f32) : 0.0_f32)
                  when "%"  then ri != 0 ? (li % ri) : 0
                  when "<<" then li << ri
                  when ">>" then li >> ri
                  when "&"  then li & ri
                  when "|"  then li | ri
                  when "^"  then li ^ ri
                  else           return nil
                  end
          return ConstValue.new(ConstType::Int32, int_val: res_i, uint_val: res_i.to_u32!)
        end
        nil
      else
        nil
      end
    end

    private def resolve_constant_path(node : Crystal::Path) : ConstValue
      if node.names.size >= 2
        ename = node.names[0...-1].join("::")
        mname = node.names.last
        emap = @enums[ename]? || @enums[ename.split("::").last]? || @enums.find { |(k, _)| k.ends_with?("::#{ename}") }.try(&.[1])
        if emap
          if val = emap[mname]?
            return ConstValue.new(ConstType::Int32, int_val: val.to_i32)
          elsif ename == "Actions" || ename == "Citrine::Actions"
            new_val = (emap.values.max? || 0_i64) + 1_i64
            emap[mname] = new_val
            return ConstValue.new(ConstType::Int32, int_val: new_val.to_i32)
          else
            compile_error("Enum '#{ename}' has no member '#{mname}'.", node)
          end
        elsif ename == "Actions" || ename == "Citrine::Actions"
          emap = @enums[ename] = Hash(String, Int64).new
          emap["None"] = 0_i64
          new_val = 1_i64
          emap[mname] = new_val
          return ConstValue.new(ConstType::Int32, int_val: new_val.to_i32)
        end
      elsif node.names.size == 1
        mname = node.names.first
        @enums.each do |_, emap|
          if val = emap[mname]?
            return ConstValue.new(ConstType::Int32, int_val: val.to_i32)
          end
        end
      end

      str = node.names.join("::")

      # Prioritize user-defined program constants (including namespace-scoped)
      lookup_candidates = [str]
      if node.names.size == 1
        if ns = @current_namespace
          lookup_candidates.unshift("#{ns}::#{str}")
        end
        lookup_candidates << node.names.last
      end

      lookup_candidates.each do |cand|
        if ast_node = @program_constants[cand]?
          if evaluated = eval_constant_ast(ast_node)
            return evaluated
          end
        end
      end
      case str
      when "GL::POINTS", "GLMode::Points", "Citrine::GL::POINTS", "Citrine::GL::Mode::Points"                                 then ConstValue.new(ConstType::Int32, int_val: 0)
      when "GL::LINES", "GLMode::Lines", "Citrine::GL::LINES", "Citrine::GL::Mode::Lines"                                     then ConstValue.new(ConstType::Int32, int_val: 1)
      when "GL::LINE_STRIP", "GLMode::LineStrip", "Citrine::GL::LINE_STRIP", "Citrine::GL::Mode::LineStrip"                   then ConstValue.new(ConstType::Int32, int_val: 2)
      when "GL::LINE_LOOP", "GLMode::LineLoop", "Citrine::GL::LINE_LOOP", "Citrine::GL::Mode::LineLoop"                       then ConstValue.new(ConstType::Int32, int_val: 3)
      when "GL::TRIANGLES", "GLMode::Triangles", "Citrine::GL::TRIANGLES", "Citrine::GL::Mode::Triangles"                     then ConstValue.new(ConstType::Int32, int_val: 4)
      when "GL::TRIANGLE_STRIP", "GLMode::TriangleStrip", "Citrine::GL::TRIANGLE_STRIP", "Citrine::GL::Mode::TriangleStrip"   then ConstValue.new(ConstType::Int32, int_val: 5)
      when "GL::TRIANGLE_FAN", "GLMode::TriangleFan", "Citrine::GL::TRIANGLE_FAN", "Citrine::GL::Mode::TriangleFan"           then ConstValue.new(ConstType::Int32, int_val: 6)
      when "GL::QUADS", "GLMode::Quads", "Citrine::GL::QUADS", "Citrine::GL::Mode::Quads"                                     then ConstValue.new(ConstType::Int32, int_val: 7)
      when "GL::CULL_NONE", "Citrine::GL::CULL_NONE", "CullMode::None", "Citrine::CullMode::None"                             then ConstValue.new(ConstType::Int32, int_val: 0)
      when "GL::CULL_BACK", "Citrine::GL::CULL_BACK", "CullMode::Back", "Citrine::CullMode::Back"                             then ConstValue.new(ConstType::Int32, int_val: 1)
      when "GL::CULL_FRONT", "Citrine::GL::CULL_FRONT", "CullMode::Front", "Citrine::CullMode::Front"                         then ConstValue.new(ConstType::Int32, int_val: 2)
      when "BlendMode::Opaque", "Citrine::BlendMode::Opaque", "GL::BLEND_NONE", "Citrine::GL::BLEND_NONE"                     then ConstValue.new(ConstType::Int32, int_val: 0)
      when "BlendMode::Alpha", "Citrine::BlendMode::Alpha", "GL::BLEND_ALPHA", "Citrine::GL::BLEND_ALPHA"                     then ConstValue.new(ConstType::Int32, int_val: 1)
      when "BlendMode::Additive", "Citrine::BlendMode::Additive", "GL::BLEND_ADD", "Citrine::GL::BLEND_ADD"                   then ConstValue.new(ConstType::Int32, int_val: 2)
      when "BlendMode::Subtractive", "Citrine::BlendMode::Subtractive", "GL::BLEND_SUBTRACT", "Citrine::GL::BLEND_SUBTRACT"   then ConstValue.new(ConstType::Int32, int_val: 3)
      when "BlendMode::FixedMix", "Citrine::BlendMode::FixedMix", "GL::BLEND_FIXED", "Citrine::GL::BLEND_FIXED"               then ConstValue.new(ConstType::Int32, int_val: 4)
      when "BlendMode::DestAlpha", "Citrine::BlendMode::DestAlpha", "GL::BLEND_DEST_ALPHA", "Citrine::GL::BLEND_DEST_ALPHA"   then ConstValue.new(ConstType::Int32, int_val: 5)
      when "BlendMode::PureAdd", "Citrine::BlendMode::PureAdd", "GL::BLEND_PURE_ADD", "Citrine::GL::BLEND_PURE_ADD"           then ConstValue.new(ConstType::Int32, int_val: 6)
      when "BlendMode::Difference", "Citrine::BlendMode::Difference", "GL::BLEND_DIFFERENCE", "Citrine::GL::BLEND_DIFFERENCE" then ConstValue.new(ConstType::Int32, int_val: 7)
      when "GL::GS_CS", "Citrine::GL::GS_CS", "GL::GS_AS", "Citrine::GL::GS_AS",
           "GL::GS_SRC_COLOR", "Citrine::GL::GS_SRC_COLOR", "GL::GS_SRC_ALPHA", "Citrine::GL::GS_SRC_ALPHA" then ConstValue.new(ConstType::Int32, int_val: 0)
      when "GL::GS_CD", "Citrine::GL::GS_CD", "GL::GS_AD", "Citrine::GL::GS_AD",
           "GL::GS_DST_COLOR", "Citrine::GL::GS_DST_COLOR", "GL::GS_DST_ALPHA", "Citrine::GL::GS_DST_ALPHA" then ConstValue.new(ConstType::Int32, int_val: 1)
      when "GL::GS_ZERO", "Citrine::GL::GS_ZERO", "GL::GS_FIX", "Citrine::GL::GS_FIX" then ConstValue.new(ConstType::Int32, int_val: 2)
      when "Button::Cross", "Citrine::Button::Cross"                                  then ConstValue.new(ConstType::Int32, int_val: Button::Cross.value.to_i32)
      when "Button::Circle", "Citrine::Button::Circle"                                then ConstValue.new(ConstType::Int32, int_val: Button::Circle.value.to_i32)
      when "Button::Square", "Citrine::Button::Square"                                then ConstValue.new(ConstType::Int32, int_val: Button::Square.value.to_i32)
      when "Button::Triangle", "Citrine::Button::Triangle"                            then ConstValue.new(ConstType::Int32, int_val: Button::Triangle.value.to_i32)
      when "Button::Up", "Citrine::Button::Up"                                        then ConstValue.new(ConstType::Int32, int_val: Button::Up.value.to_i32)
      when "Button::Down", "Citrine::Button::Down"                                    then ConstValue.new(ConstType::Int32, int_val: Button::Down.value.to_i32)
      when "Button::Left", "Citrine::Button::Left"                                    then ConstValue.new(ConstType::Int32, int_val: Button::Left.value.to_i32)
      when "Button::Right", "Citrine::Button::Right"                                  then ConstValue.new(ConstType::Int32, int_val: Button::Right.value.to_i32)
      when "Button::L1", "Citrine::Button::L1"                                        then ConstValue.new(ConstType::Int32, int_val: Button::L1.value.to_i32)
      when "Button::R1", "Citrine::Button::R1"                                        then ConstValue.new(ConstType::Int32, int_val: Button::R1.value.to_i32)
      when "Button::L2", "Citrine::Button::L2"                                        then ConstValue.new(ConstType::Int32, int_val: Button::L2.value.to_i32)
      when "Button::R2", "Citrine::Button::R2"                                        then ConstValue.new(ConstType::Int32, int_val: Button::R2.value.to_i32)
      when "Button::L3", "Citrine::Button::L3"                                        then ConstValue.new(ConstType::Int32, int_val: Button::L3.value.to_i32)
      when "Button::R3", "Citrine::Button::R3"                                        then ConstValue.new(ConstType::Int32, int_val: Button::R3.value.to_i32)
      when "Button::Start", "Citrine::Button::Start"                                  then ConstValue.new(ConstType::Int32, int_val: Button::Start.value.to_i32)
      when "Button::Select", "Citrine::Button::Select"                                then ConstValue.new(ConstType::Int32, int_val: Button::Select.value.to_i32)
      when "Port::Port1", "Port::Player1", "Citrine::Port::Port1", "Citrine::Port::Player1",
           "MemoryCard::Port::Slot1", "Citrine::MemoryCard::Port::Slot1", "MemoryCard::SLOT1", "Citrine::MemoryCard::SLOT1" then ConstValue.new(ConstType::Int32, int_val: 0)
      when "Port::Port2", "Port::Player2", "Citrine::Port::Port2", "Citrine::Port::Player2",
           "MemoryCard::Port::Slot2", "Citrine::MemoryCard::Port::Slot2", "MemoryCard::SLOT2", "Citrine::MemoryCard::SLOT2" then ConstValue.new(ConstType::Int32, int_val: 1)
      when "Mouse::MOUSE_BUTTON_LEFT", "Input::Mouse::MOUSE_BUTTON_LEFT", "Citrine::Input::Mouse::MOUSE_BUTTON_LEFT"       then ConstValue.new(ConstType::Int32, int_val: 0)
      when "Mouse::MOUSE_BUTTON_RIGHT", "Input::Mouse::MOUSE_BUTTON_RIGHT", "Citrine::Input::Mouse::MOUSE_BUTTON_RIGHT"    then ConstValue.new(ConstType::Int32, int_val: 1)
      when "Mouse::MOUSE_BUTTON_MIDDLE", "Input::Mouse::MOUSE_BUTTON_MIDDLE", "Citrine::Input::Mouse::MOUSE_BUTTON_MIDDLE" then ConstValue.new(ConstType::Int32, int_val: 2)
      when "Keyboard::MOD_LCTRL", "Input::Keyboard::MOD_LCTRL", "Citrine::Input::Keyboard::MOD_LCTRL"                      then ConstValue.new(ConstType::Int32, int_val: 0xE0)
      when "Keyboard::MOD_LSHIFT", "Input::Keyboard::MOD_LSHIFT", "Citrine::Input::Keyboard::MOD_LSHIFT"                   then ConstValue.new(ConstType::Int32, int_val: 0xE1)
      when "Keyboard::MOD_LALT", "Input::Keyboard::MOD_LALT", "Citrine::Input::Keyboard::MOD_LALT"                         then ConstValue.new(ConstType::Int32, int_val: 0xE2)
      when "Keyboard::MOD_RCTRL", "Input::Keyboard::MOD_RCTRL", "Citrine::Input::Keyboard::MOD_RCTRL"                      then ConstValue.new(ConstType::Int32, int_val: 0xE4)
      when "Keyboard::MOD_RSHIFT", "Input::Keyboard::MOD_RSHIFT", "Citrine::Input::Keyboard::MOD_RSHIFT"                   then ConstValue.new(ConstType::Int32, int_val: 0xE5)
      when "Keyboard::MOD_RALT", "Input::Keyboard::MOD_RALT", "Citrine::Input::Keyboard::MOD_RALT"                         then ConstValue.new(ConstType::Int32, int_val: 0xE6)
      when "PI", "Math::PI", "Citrine::Math::PI"                                                                           then ConstValue.new(ConstType::Float32, float_val: 3.14159265_f32)
      when "TAU", "Math::TAU", "Citrine::Math::TAU"                                                                        then ConstValue.new(ConstType::Float32, float_val: 6.28318531_f32)
      when "E", "Math::E", "Citrine::Math::E"                                                                              then ConstValue.new(ConstType::Float32, float_val: 2.71828183_f32)
      when "Float32::MAX", "Float64::MAX"                                                                                  then ConstValue.new(ConstType::Float32, float_val: Float32::MAX)
      when "Float32::MIN", "Float64::MIN"                                                                                  then ConstValue.new(ConstType::Float32, float_val: Float32::MIN)
      when "Float32::INFINITY", "Float64::INFINITY"                                                                        then ConstValue.new(ConstType::Float32, float_val: Float32::INFINITY)
      when "Int32::MAX"                                                                                                    then ConstValue.new(ConstType::Int32, int_val: Int32::MAX, uint_val: Int32::MAX.to_u32!)
      when "Int32::MIN"                                                                                                    then ConstValue.new(ConstType::Int32, int_val: Int32::MIN, uint_val: Int32::MIN.to_u32!)
      when "UInt32::MAX"                                                                                                   then ConstValue.new(ConstType::Int32, int_val: -1_i32, uint_val: UInt32::MAX)
      when "UInt32::MIN", "UInt16::MIN", "UInt8::MIN"                                                                      then ConstValue.new(ConstType::Int32, int_val: 0)
      when "UInt16::MAX"                                                                                                   then ConstValue.new(ConstType::Int32, int_val: 65535)
      when "UInt8::MAX"                                                                                                    then ConstValue.new(ConstType::Int32, int_val: 255)
      when "Color::White", "Citrine::Color::White"                                                                         then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(255_u8, 255_u8, 255_u8, 255_u8).to_u32)
      when "Color::Black", "Citrine::Color::Black"                                                                         then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(0_u8, 0_u8, 0_u8, 255_u8).to_u32)
      when "Color::Red", "Citrine::Color::Red"                                                                             then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(255_u8, 0_u8, 0_u8, 255_u8).to_u32)
      when "Color::Green", "Citrine::Color::Green"                                                                         then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(0_u8, 255_u8, 0_u8, 255_u8).to_u32)
      when "Color::Blue", "Citrine::Color::Blue"                                                                           then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(0_u8, 0_u8, 255_u8, 255_u8).to_u32)
      when "Color::Yellow", "Citrine::Color::Yellow"                                                                       then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(255_u8, 255_u8, 0_u8, 255_u8).to_u32)
      when "Color::Cyan", "Citrine::Color::Cyan"                                                                           then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(0_u8, 255_u8, 255_u8, 255_u8).to_u32)
      when "Color::Magenta", "Citrine::Color::Magenta"                                                                     then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(255_u8, 0_u8, 255_u8, 255_u8).to_u32)
      when "Color::Gray", "Citrine::Color::Gray"                                                                           then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(128_u8, 128_u8, 128_u8, 255_u8).to_u32)
      when "Color::DarkGray", "Citrine::Color::DarkGray"                                                                   then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(80_u8, 80_u8, 80_u8, 255_u8).to_u32)
      when "Color::LightGray", "Citrine::Color::LightGray"                                                                 then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(200_u8, 200_u8, 200_u8, 255_u8).to_u32)
      when "Color::Orange", "Citrine::Color::Orange"                                                                       then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(255_u8, 165_u8, 0_u8, 255_u8).to_u32)
      when "Color::Purple", "Citrine::Color::Purple"                                                                       then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(128_u8, 0_u8, 128_u8, 255_u8).to_u32)
      when "Color::Gold", "Citrine::Color::Gold"                                                                           then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(255_u8, 203_u8, 0_u8, 255_u8).to_u32)
      when "Color::SkyBlue", "Citrine::Color::SkyBlue"                                                                     then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(102_u8, 191_u8, 255_u8, 255_u8).to_u32)
      when "Color::RayWhite", "Citrine::Color::RayWhite"                                                                   then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(245_u8, 245_u8, 245_u8, 255_u8).to_u32)
      when "Color::Pink", "Citrine::Color::Pink"                                                                           then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(255_u8, 109_u8, 194_u8, 255_u8).to_u32)
      when "Color::Lime", "Citrine::Color::Lime"                                                                           then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(0_u8, 158_u8, 47_u8, 255_u8).to_u32)
      when "Color::DarkBlue", "Citrine::Color::DarkBlue"                                                                   then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(0_u8, 82_u8, 172_u8, 255_u8).to_u32)
      when "Color::DarkGreen", "Citrine::Color::DarkGreen"                                                                 then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(0_u8, 117_u8, 44_u8, 255_u8).to_u32)
      when "Color::Transparent", "Citrine::Color::Transparent"                                                             then ConstValue.new(ConstType::Color, uint_val: ColorVal.new(0_u8, 0_u8, 0_u8, 0_u8).to_u32)
      when "TextAlign::Left", "Citrine::TextAlign::Left"                                                                   then ConstValue.new(ConstType::Int32, int_val: 0)
      when "TextAlign::Center", "Citrine::TextAlign::Center"                                                               then ConstValue.new(ConstType::Int32, int_val: 1)
      when "TextAlign::Right", "Citrine::TextAlign::Right"                                                                 then ConstValue.new(ConstType::Int32, int_val: 2)
      when "VideoMode::EDTV_480P", "Citrine::VideoMode::EDTV_480P"                                                         then ConstValue.new(ConstType::Int32, int_val: 0)
      when "VideoMode::NTSC_480I", "Citrine::VideoMode::NTSC_480I"                                                         then ConstValue.new(ConstType::Int32, int_val: 1)
      when "VideoMode::PAL_576I", "Citrine::VideoMode::PAL_576I"                                                           then ConstValue.new(ConstType::Int32, int_val: 2)
      else
        if t_id = resolve_type_id(str)
          return ConstValue.new(ConstType::Int32, int_val: t_id.to_i32)
        end

        if ast_node = @program_constants[str]? || @program_constants[node.names.last]?
          if evaluated = eval_constant_ast(ast_node)
            return evaluated
          end
          return ConstValue.new(ConstType::Int32, int_val: 0)
        end

        if str.starts_with?("Button::") || str.starts_with?("Citrine::Button::")
          compile_error("Unknown button constant '#{str}'. Valid buttons are: Cross, Circle, Square, Triangle, Up, Down, Left, Right, L1, R1, L2, R2, L3, R3, Start, Select.", node)
        elsif str.starts_with?("Port::") || str.starts_with?("Citrine::Port::")
          compile_error("Unknown controller port '#{str}'. Valid ports are: Port1, Port2 (or Player1, Player2).", node)
        elsif str.starts_with?("Color::") || str.starts_with?("Citrine::Color::")
          compile_error("Unknown color constant '#{str}'.", node)
        elsif str.starts_with?("GL::") || str.starts_with?("Citrine::GL::") || str.starts_with?("GLMode::")
          compile_error("Unknown GL constant '#{str}'.", node)
        elsif str.starts_with?("Actions::")
          emap = @enums["Actions"] ||= Hash(String, Int64).new
          mname = str.split("::").last
          val = emap[mname]? || ((emap.values.max? || 0_i64) + 1_i64)
          emap[mname] = val
          return ConstValue.new(ConstType::Int32, int_val: val.to_i32)
        else
          compile_error("Undefined constant '#{str}'.", node)
        end
      end
    end

    # Flow-sensitive type narrowing extraction for `if` / `unless` / `&&`
    private def extract_type_narrowings(cond : Crystal::ASTNode) : Tuple(Hash(String, String), Hash(String, String))
      truthy = Hash(String, String).new
      falsy = Hash(String, String).new

      case cond
      when Crystal::IsA
        if cond.obj.is_a?(Crystal::Var)
          vname = cond.obj.as(Crystal::Var).name
          target_t = normalize_type_name(cond.const.to_s)
          truthy[vname] = target_t
          if target_t == "Nil" && (prev = @var_types[vname]?)
            stripped = strip_nilable_type(prev)
            falsy[vname] = stripped if stripped != prev
          end
        end
      when Crystal::Not
        sub_t, sub_f = extract_type_narrowings(cond.exp)
        return {sub_f, sub_t}
      when Crystal::And
        lt, _ = extract_type_narrowings(cond.left)
        rt, _ = extract_type_narrowings(cond.right)
        lt.each { |k, v| truthy[k] = v }
        rt.each { |k, v| truthy[k] = v }
      when Crystal::Var
        if prev = @var_types[cond.name]?
          stripped = strip_nilable_type(prev)
          if stripped != prev
            truthy[cond.name] = stripped
            falsy[cond.name] = "Nil"
          end
        end
      when Crystal::Assign
        if cond.target.is_a?(Crystal::Var)
          vname = cond.target.as(Crystal::Var).name
          if inf = infer_expr_type(cond.value)
            stripped = strip_nilable_type(inf)
            truthy[vname] = stripped
          end
        end
      when Crystal::Call
        if cond.name == "nil?" && cond.args.empty? && cond.obj.is_a?(Crystal::Var)
          vname = cond.obj.as(Crystal::Var).name
          truthy[vname] = "Nil"
          if prev = @var_types[vname]?
            stripped = strip_nilable_type(prev)
            falsy[vname] = stripped if stripped != prev
          end
        elsif cond.name == "!" && cond.args.empty? && cond.obj
          sub_t, sub_f = extract_type_narrowings(cond.obj.not_nil!)
          return {sub_f, sub_t}
        end
      end

      {truthy, falsy}
    end

    private def strip_nilable_type(t : String) : String
      if t.ends_with?("?")
        t[0...-1]
      elsif t.includes?("|")
        parts = t.split("|").map(&.strip).reject { |p| p == "Nil" || p == "::Nil" }
        parts.size == 1 ? normalize_type_name(parts[0]) : t
      else
        t
      end
    end

    private def compute_static_sizeof(type_node : Crystal::ASTNode, instance_mode : Bool = false) : Int32
      raw = (type_node.is_a?(Crystal::TypeOf) ? infer_typeof_string(type_node) : type_node.to_s).strip.gsub(/^::/, "")
      if !instance_mode
        case raw
        when "UInt8", "Int8", "Bool"                         then return 1
        when "UInt16", "Int16"                               then return 2
        when "Int32", "UInt32", "Float32", "Char", "Pointer" then return 4
        when "Int64", "UInt64", "Float64"                    then return 8
        end
      end
      t_str = type_node.is_a?(Crystal::TypeOf) ? raw : normalize_type_name(type_node.to_s)

      if cls = (@classes[t_str]? || @classes[t_str.split("::").last]?)
        fc = ::Math.max(cls.fields.size, 1)
        if instance_mode
          payload = ((fc * 4) + 15) & ~15
          return 16 + payload
        elsif cls.is_struct
          return fc * 4
        else
          return 4
        end
      end
      instance_mode ? 32 : 4
    end

    private def compute_static_alignof(type_node : Crystal::ASTNode, instance_mode : Bool = false) : Int32
      return 16 if instance_mode
      raw = (type_node.is_a?(Crystal::TypeOf) ? infer_typeof_string(type_node) : type_node.to_s).strip.gsub(/^::/, "")
      case raw
      when "UInt8", "Int8", "Bool" then 1
      when "UInt16", "Int16"       then 2
      when "Int64", "UInt64"       then 8
      else                              4
      end
    end

    private def compute_static_offsetof(node : Crystal::OffsetOf) : Int32
      t_node = node.offsetof_type
      t_str = if t_node.is_a?(Crystal::Generic)
                ensure_generic_instantiated(t_node.name.to_s, t_node.type_vars.map(&.to_s))
              elsif t_node.is_a?(Crystal::TypeOf)
                infer_typeof_string(t_node)
              else
                normalize_type_name(t_node.to_s)
              end
      cls = @classes[t_str]? || @classes[t_str.split("::").last]?
      unless cls
        compile_error("Unknown type '#{t_node}' in offsetof", node)
      end
      fname = node.offset.to_s.gsub(/^@/, "")
      if fidx = cls.fields[fname]?
        fidx * 4
      else
        compile_error("Unknown field '@#{fname}' on '#{cls.name}' in offsetof", node)
      end
    end

    private def infer_typeof_string(node : Crystal::TypeOf) : String
      types = node.expressions.map { |e| infer_expr_type(e) || "Int32" }.uniq
      types.size == 1 ? types.first : types.join(" | ")
    end
  end
end
