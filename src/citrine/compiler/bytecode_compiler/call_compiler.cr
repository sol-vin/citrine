require "compiler/crystal/syntax"
require "./types"
require "../opcode"
require "../register_alloc"

module Citrine
  class BytecodeCompiler
    private def module_responds_to_with_call?(mod_name : String, method_name : String) : Bool
      if mi = @modules[mod_name]?
        return true if mi.methods.has_key?(method_name) || !mi.method_missing_macro.nil?
      end
      return true if @program_defs.keys.any? do |k|
                       k == "#{mod_name}.#{method_name}" || k.starts_with?("#{mod_name}.#{method_name}$") ||
                       k == "#{mod_name}::#{method_name}" || k.starts_with?("#{mod_name}::#{method_name}$")
                     end
      if mod_name == "Citrine::Draw2D" || mod_name == "Draw2D"
        return ["rect", "rect_outline", "rect_gradient_v", "rect_gradient_h", "rect_rounded", "circle", "circle_outline", "line", "triangle", "poly", "text", "font_text", "sprite", "sprite_ex", "scissor", "clear_scissor", "push_matrix", "pop_matrix", "translate", "rotate", "scale", "blend_mode"].includes?(method_name)
      elsif mod_name == "Citrine::UI" || mod_name == "UI"
        return ["panel", "label", "button", "checkbox", "slider_float", "slider_int", "progress_bar", "separator", "spacing", "row"].includes?(method_name)
      end
      false
    end

    private def with_scope_responds_to?(ws : WithScopeEntry, method_name : String) : Bool
      cls = ws.cls || (ws.type_name ? resolve_class_info(ws.type_name.not_nil!.split("(").first.strip) : nil)
      if cls
        curr : ClassInfo? = cls
        seen = Set(String).new
        while curr && !seen.includes?(curr.name)
          seen << curr.name
          return true if curr.methods.has_key?(method_name) || !curr.method_missing_macro.nil?
          cname = curr.name
          return true if @program_defs.keys.any? { |k| k == "#{cname}##{method_name}" || k.starts_with?("#{cname}##{method_name}$") }
          curr = curr.superclass_name.try { |sn| resolve_class_info(sn) }
        end
      elsif t = ws.type_name
        if t == "IO::Memory" || t == "MemoryIO"
          return ["<<", "print", "puts", "write", "write_byte", "write_bytes", "to_s", "bytesize", "size", "pos", "tell", "seek", "rewind", "clear", "close", "closed?", "eof?", "gets", "read_byte", "read_u8", "read_u16", "read_i16", "read_i32", "read_u32", "read_f32", "read_string"].includes?(method_name)
        elsif t == "Array" || t.starts_with?("Array(")
          return ["<<", "push", "pop", "shift", "unshift", "size", "empty?", "clear", "first", "last", "includes?", "reverse!", "sort!", "concat", "delete", "delete_at", "each", "map", "select", "reject", "join", "sum", "min", "max"].includes?(method_name)
        elsif t == "Hash" || t.starts_with?("Hash(")
          return ["[]", "[]=", "[]?", "size", "empty?", "clear", "has_key?", "keys", "values", "delete", "each"].includes?(method_name)
        elsif t == "String"
          return ["size", "bytesize", "empty?", "upcase", "downcase", "strip", "chomp", "includes?", "starts_with?", "ends_with?", "split", "gsub", "sub", "replace", "byte_at"].includes?(method_name)
        end
      end
      false
    end

    private def compile_call(
      node : Crystal::Call,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      # Crystal `with <receiver> yield` scope stack resolution (innermost scope first, preserving caller lexical `self`/`@ivar`)
      if node.obj.nil? && !@with_scopes.empty? &&
         !(node.args.empty? && node.named_args.nil? && node.block.nil? && node.block_arg.nil? && allocator.get_local(node.name)) &&
         !["super", "previous_def", "asm", "raise", "puts", "print", "p", "typeof", "sizeof", "instance_sizeof", "offsetof", "pointerof"].includes?(node.name)
        (@with_scopes.size - 1).downto(0) do |ws_i|
          ws = @with_scopes[ws_i]
          if (mpath = ws.mod_path) && module_responds_to_with_call?(mpath.names.join("::"), node.name)
            rewritten_m = Crystal::Call.new(mpath.clone, node.name, node.args, node.block, node.block_arg, node.named_args)
            return compile_call(rewritten_m, allocator, instructions, fn)
          elsif (sreg = ws.reg) && with_scope_responds_to?(ws, node.name)
            with_var = "__with_recv_#{ws_i}_#{sreg}"
            w_reg = allocator.allocate_local(with_var)
            instructions << Instruction.encode_abc(Opcode::Move, w_reg, sreg, 0_u8) if w_reg != sreg
            prev_wt = @var_types[with_var]?
            @var_types[with_var] = ws.cls.try(&.name) || ws.type_name || "Object"
            rewritten_o = Crystal::Call.new(Crystal::Var.new(with_var), node.name, node.args, node.block, node.block_arg, node.named_args)
            res_w = compile_call(rewritten_o, allocator, instructions, fn)
            if pwt = prev_wt
              @var_types[with_var] = pwt
            end
            return res_w
          end
        end
      elsif node.obj.nil? && !@with_scopes.empty? && (node.name == "puts" || node.name == "print")
        # Allow `puts` / `print` on explicit `with io yield` when receiver is `IO::Memory` or defines `#puts` / `#print`
        (@with_scopes.size - 1).downto(0) do |ws_i|
          ws = @with_scopes[ws_i]
          if (sreg = ws.reg) && with_scope_responds_to?(ws, node.name)
            with_var = "__with_recv_#{ws_i}_#{sreg}"
            w_reg = allocator.allocate_local(with_var)
            instructions << Instruction.encode_abc(Opcode::Move, w_reg, sreg, 0_u8) if w_reg != sreg
            @var_types[with_var] = ws.cls.try(&.name) || ws.type_name || "Object"
            rewritten_io = Crystal::Call.new(Crystal::Var.new(with_var), node.name, node.args, node.block, node.block_arg, node.named_args)
            return compile_call(rewritten_io, allocator, instructions, fn)
          end
        end
      end

      dest = allocator.alloc_temp

      # Lexical local-variable fallback if a bare 0-arg Call matches a live local/block variable in scope
      if node.obj.nil? && node.args.empty? && node.named_args.nil? && node.block.nil? && node.block_arg.nil?
        if lreg = allocator.get_local(node.name)
          instructions << Instruction.encode_abc(Opcode::Move, dest, lreg, 0_u8)
          return dest
        end
      end

      # Crystal parses `arr[idx].field = val` as a setter Call (`name: "field="`, `obj: Call("[]")`).
      # Rewrite indexed struct field writes so they mutate in-place via `ArraySet` writeback with 0 heap bytes.
      if node.name.ends_with?("=") && node.name.bytesize > 1 &&
         node.name != "[]=" && node.name != "==" && node.name != "!=" &&
         node.name != "<=" && node.name != ">=" && node.name != "===" &&
         node.args.size == 1 && (icall = node.obj).is_a?(Crystal::Call) &&
         icall.name == "[]" && icall.obj && icall.args.size == 1 &&
         is_struct_type_name?(infer_expr_type(icall))
        allocator.free_temp(dest)
        return compile_indexed_struct_field_write(icall, node.name[0...-1], node.args[0], nil, allocator, instructions, fn)
      end

      if node.name == "asm" && (node.obj.nil? || node.obj.to_s == "Citrine")
        asm_lines = [] of String
        node.args.each do |arg|
          if arg.is_a?(Crystal::StringLiteral)
            asm_lines << arg.value
          elsif arg.is_a?(Crystal::StringInterpolation)
            text = String.build do |sb|
              arg.expressions.each do |piece|
                sb << piece.value if piece.is_a?(Crystal::StringLiteral)
              end
            end
            asm_lines << text
          elsif arg.is_a?(Crystal::NumberLiteral)
            asm_lines << arg.value
          else
            compile_error("asm arguments must be string or numeric literals (e.g. asm(\"sync.l\") or asm(0x0000000F))", arg)
          end
        end

        assembled_words = [] of UInt32
        asm_lines.each do |block_text|
          begin
            words = Citrine::MIPS::Assembler.assemble(block_text)
            assembled_words.concat(words)
          rescue ex
            compile_error("Inline assembly syntax error: #{ex.message}", node)
          end
        end

        if assembled_words.empty?
          instructions << Instruction.encode_load_int(dest, 0_u16)
        else
          assembled_words.each_with_index do |word, idx|
            const_idx = add_constant(ConstValue.new(ConstType::Int32, int_val: word.to_i32!, uint_val: word))
            is_last = (idx == assembled_words.size - 1)
            target_dest = is_last ? dest : 0_u8
            instructions << Instruction.encode_ab_imm(Opcode::InlineAsm, target_dest, const_idx.to_u16)
          end
        end
        return dest
      end

      obj_str = node.obj ? node.obj.to_s : ""

      if node.name == "boot_screen" && (obj_str.empty? || obj_str == "Citrine")
        val = node.args.first?.try(&.to_s)
        if val == "false"
          add_string("citrine:boot_screen:false")
        else
          add_string("citrine:boot_screen:true")
        end
        dest = allocator.alloc_temp
        instructions << Instruction.encode_load_nil(dest)
        return dest
      end

      if node.name == "register_overlay" && (obj_str.empty? || obj_str == "Citrine")
        compile_error("Citrine.register_overlay requires 3 arguments: (id, disc_path, source_cr)", node) if node.args.size != 3
        id_val = eval_constant_ast(node.args[0]).try(&.int_val) || node.args[0].to_s.to_i? || 0
        tgt_lit = node.args[1].is_a?(Crystal::StringLiteral) ? node.args[1].as(Crystal::StringLiteral).value : node.args[1].to_s.strip('"')
        src_lit = node.args[2].is_a?(Crystal::StringLiteral) ? node.args[2].as(Crystal::StringLiteral).value : node.args[2].to_s.strip('"')
        base_dir = @filename ? File.dirname(@filename.not_nil!) : Dir.current
        resolved_src = File.expand_path(src_lit, base_dir).gsub('\\', '/')
        clean_tgt = tgt_lit.gsub('\\', '/').lstrip('/')
        Citrine::ISO::DiscManifest.current.add_overlay(id_val, clean_tgt, resolved_src)
        add_string("citrine:overlay:#{id_val}:#{clean_tgt}:#{resolved_src}")
        instructions << Instruction.encode_load_int(dest, id_val.to_u16)
        return dest
      end

      if obj_str.empty? || obj_str == "Citrine"
        if (node.name == "rtc_seed" || (node.name == "rand" && (obj_str == "Citrine" || !@program_defs.has_key?("rand")))) && node.args.empty?
          z_reg = emit_int32_const_reg(0, allocator, instructions)
          res_reg = emit_native_call(NativeId::RtcSeed, [z_reg], allocator, instructions, dest)
          allocator.free_temp(z_reg)
          if node.name == "rand"
            mask_r = emit_int32_const_reg(0x7FFF_FFFF, allocator, instructions)
            instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, res_reg, res_reg, mask_r)
            allocator.free_temp(mask_r)
          end
          return res_reg
        elsif node.name == "rand" && node.args.size == 1 && (obj_str == "Citrine" || !@program_defs.has_key?("rand"))
          max_r = compile_node(node.args[0], allocator, instructions, fn)
          z_reg = emit_int32_const_reg(0, allocator, instructions)
          seed_r = emit_native_call(NativeId::RtcSeed, [z_reg], allocator, instructions)
          mask_r = emit_int32_const_reg(0x7FFF_FFFF, allocator, instructions)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, seed_r, seed_r, mask_r)
          instructions << Instruction.encode_rrr(Opcode::DivMod, DivModSubOp::ModS32.value, dest, seed_r, max_r)
          [max_r, z_reg, seed_r, mask_r].each { |r| allocator.free_temp(r) }
          return dest
        elsif node.name == "overlay_load" && node.args.size == 1
          path_r = compile_node(node.args[0], allocator, instructions, fn)
          z_r = emit_int32_const_reg(0, allocator, instructions)
          res_reg = emit_native_call(NativeId::OverlayLoad, [path_r, z_r], allocator, instructions, dest)
          allocator.free_temp(path_r)
          allocator.free_temp(z_r)
          return res_reg
        elsif node.name == "overlay_shared_state" && node.args.empty?
          op_reg = emit_int32_const_reg(5, allocator, instructions)
          res_reg = emit_native_call(NativeId::OverlayCall, [op_reg], allocator, instructions, dest)
          allocator.free_temp(op_reg)
          return res_reg
        elsif node.name == "system_metric" && node.args.size == 1
          op_reg = compile_node(node.args[0], allocator, instructions, fn)
          res_reg = emit_native_call(NativeId::OverlayCall, [op_reg], allocator, instructions, dest)
          allocator.free_temp(op_reg)
          return res_reg
        elsif node.name == "sound_duration" && node.args.size == 1
          id_r = compile_sound_handle_arg(node.args[0], allocator, instructions, fn)
          op_r = emit_int32_const_reg(4, allocator, instructions)
          z_r = emit_int32_const_reg(0, allocator, instructions)
          res_reg = emit_native_call(NativeId::SpuVoiceControl, [id_r, op_r, z_r, z_r, z_r, z_r], allocator, instructions, dest)
          [id_r, op_r, z_r].each { |r| allocator.free_temp(r) }
          return res_reg
        elsif node.name == "window_should_close?" && node.args.empty?
          open_r = emit_native_call(NativeId::WindowOpen, [] of UInt8, allocator, instructions)
          false_r = allocator.alloc_temp
          instructions << Instruction.encode_load_bool(false_r, false)
          instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, open_r, false_r)
          allocator.free_temp(open_r)
          allocator.free_temp(false_r)
          return dest
        elsif (node.name == "set_viewport" || node.name == "set_scissor") && node.args.size == 4
          op_r = emit_int32_const_reg(node.name == "set_viewport" ? 1 : 2, allocator, instructions)
          x_r = compile_2d_int32_arg(node.args[0], allocator, instructions, fn)
          y_r = compile_2d_int32_arg(node.args[1], allocator, instructions, fn)
          w_r = compile_2d_int32_arg(node.args[2], allocator, instructions, fn)
          h_r = compile_2d_int32_arg(node.args[3], allocator, instructions, fn)
          res_reg = emit_native_call(NativeId::SetViewport, [op_r, x_r, y_r, w_r, h_r], allocator, instructions, dest)
          [op_r, x_r, y_r, w_r, h_r].each { |r| allocator.free_temp(r) }
          return res_reg
        elsif (node.name == "reset_viewport" || node.name == "reset_scissor") && node.args.empty?
          z_r = emit_int32_const_reg(0, allocator, instructions)
          res_reg = emit_native_call(NativeId::SetViewport, [z_r, z_r, z_r, z_r, z_r], allocator, instructions, dest)
          allocator.free_temp(z_r)
          return res_reg
        elsif (node.name == "get_screen_width" || node.name == "screen_width") && node.args.empty?
          instructions << Instruction.encode_load_int(dest, 640_u16)
          return dest
        elsif (node.name == "get_screen_height" || node.name == "screen_height") && node.args.empty?
          vm_r = emit_native_call(NativeId::GetVideoMode, [] of UInt8, allocator, instructions)
          pal_r = emit_int32_const_reg(2, allocator, instructions)
          cmp_r = allocator.alloc_temp
          instructions << Instruction.encode_cmp(CompareSubOp::Eq, cmp_r, vm_r, pal_r)
          instructions << Instruction.encode_load_int(dest, 448_u16)
          j_ntsc = instructions.size
          instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
          instructions << Instruction.encode_load_int(dest, 512_u16)
          instructions[j_ntsc] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - j_ntsc - 1).to_i16)
          [vm_r, pal_r, cmp_r].each { |r| allocator.free_temp(r) }
          return dest
        elsif node.name == "draw_text_ex" && node.args.size >= 4 && node.args.size <= 7
          font_expr = node.args[0]
          text_expr = node.args[1]
          x_expr = Crystal::Call.new(node.args[2], "to_i32")
          y_expr = Crystal::Call.new(node.args[3], "to_i32")
          draw_args = [text_expr, x_expr.as(Crystal::ASTNode), y_expr.as(Crystal::ASTNode)]
          if node.args.size >= 5
            draw_args << Crystal::Call.new(node.args[4], "to_i32")
          end
          if node.args.size == 6
            draw_args << node.args[5]
          elsif node.args.size == 7
            draw_args << node.args[6]
          end
          delegated = Crystal::Call.new(font_expr, "draw", draw_args)
          res_r = compile_node(delegated, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, res_r, 0_u8)
          allocator.free_temp(res_r)
          return dest
        elsif node.name == "draw_fps" && node.args.size <= 4
          x_expr = node.args[0]? || Crystal::NumberLiteral.new(16)
          y_expr = node.args[1]? || Crystal::NumberLiteral.new(16)
          sz_expr = node.args[2]? || Crystal::NumberLiteral.new(16)
          col_expr = node.args[3]? || Crystal::Path.new(["Citrine", "Color", "LIME"])
          fps_call = Crystal::Call.new(Crystal::Path.new(["Citrine"]), "get_fps")
          interp = Crystal::StringInterpolation.new([fps_call.as(Crystal::ASTNode), Crystal::StringLiteral.new(" FPS").as(Crystal::ASTNode)])
          dt_call = Crystal::Call.new(
            Crystal::Path.new(["Citrine"]),
            "draw_text",
            [interp.as(Crystal::ASTNode), x_expr, y_expr, sz_expr, col_expr]
          )
          res_r = compile_node(dt_call, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, res_r, 0_u8)
          allocator.free_temp(res_r)
          return dest
        elsif node.name == "draw_rectangle_rec" && node.args.size == 2
          rec_expr = node.args[0]
          col_expr = node.args[1]
          dr_call = Crystal::Call.new(
            Crystal::Path.new(["Citrine"]),
            "draw_rectangle",
            [
              Crystal::Call.new(rec_expr, "x").as(Crystal::ASTNode),
              Crystal::Call.new(rec_expr, "y").as(Crystal::ASTNode),
              Crystal::Call.new(rec_expr, "width").as(Crystal::ASTNode),
              Crystal::Call.new(rec_expr, "height").as(Crystal::ASTNode),
              col_expr,
            ]
          )
          res_r = compile_node(dr_call, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, res_r, 0_u8)
          allocator.free_temp(res_r)
          return dest
        elsif node.name == "draw_circle_lines" && node.args.size == 4
          cx_r = compile_gl_float32_arg(node.args[0], allocator, instructions, fn)
          cy_r = compile_gl_float32_arg(node.args[1], allocator, instructions, fn)
          rad_r = compile_gl_float32_arg(node.args[2], allocator, instructions, fn)
          col_r = compile_node(node.args[3], allocator, instructions, fn)
          seq = allocator.alloc_contiguous(5)
          segs = 24
          step_ang = (2.0_f32 * 3.14159265_f32) / segs.to_f32
          prev_x = allocator.alloc_temp
          prev_y = allocator.alloc_temp
          cur_x = allocator.alloc_temp
          cur_y = allocator.alloc_temp
          cos_r = allocator.alloc_temp
          sin_r = allocator.alloc_temp
          dx_r = allocator.alloc_temp
          dy_r = allocator.alloc_temp
          fx_r = allocator.alloc_temp
          fy_r = allocator.alloc_temp
          (0..segs).each do |si|
            ang = si.to_f32 * step_ang
            c_idx = add_constant(ConstValue.new(ConstType::Float32, float_val: ::Math.cos(ang).to_f32))
            s_idx = add_constant(ConstValue.new(ConstType::Float32, float_val: ::Math.sin(ang).to_f32))
            instructions << Instruction.encode_ab_imm(Opcode::LoadConst, cos_r, c_idx.to_u16)
            instructions << Instruction.encode_ab_imm(Opcode::LoadConst, sin_r, s_idx.to_u16)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fmul.value, dx_r, rad_r, cos_r)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fmul.value, dy_r, rad_r, sin_r)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fadd.value, fx_r, cx_r, dx_r)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fadd.value, fy_r, cy_r, dy_r)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, cur_x, fx_r, 0_u8)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, cur_y, fy_r, 0_u8)
            if si > 0
              instructions << Instruction.encode_abc(Opcode::Move, seq, prev_x, 0_u8)
              instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, prev_y, 0_u8)
              instructions << Instruction.encode_abc(Opcode::Move, (seq + 2).to_u8, cur_x, 0_u8)
              instructions << Instruction.encode_abc(Opcode::Move, (seq + 3).to_u8, cur_y, 0_u8)
              instructions << Instruction.encode_abc(Opcode::Move, (seq + 4).to_u8, col_r, 0_u8)
              instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::DrawLine))
            end
            instructions << Instruction.encode_abc(Opcode::Move, prev_x, cur_x, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, prev_y, cur_y, 0_u8)
          end
          5.times { |k| allocator.free_temp((seq + k).to_u8) }
          [cx_r, cy_r, rad_r, col_r, prev_x, prev_y, cur_x, cur_y, cos_r, sin_r, dx_r, dy_r, fx_r, fy_r].each { |r| allocator.free_temp(r) }
          return dest
        elsif node.name == "load_music_stream" && (node.args.size == 1 || node.args.size == 2)
          load_call = Crystal::Call.new(Crystal::Path.new(["Music"]), "load", node.args)
          res_r = compile_node(load_call, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, res_r, 0_u8)
          allocator.free_temp(res_r)
          return dest
        elsif node.name == "play_music_stream" && node.args.size == 1
          m_arg = node.args[0]
          m_type = infer_expr_type(m_arg)
          play_expr = if m_type == "Music" || m_type == "Citrine::Music"
                        Crystal::Call.new(m_arg, "play")
                      else
                        Crystal::Call.new(Crystal::Path.new(["Citrine"]), "play_stream", [m_arg])
                      end
          res_r = compile_node(play_expr, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, res_r, 0_u8)
          allocator.free_temp(res_r)
          return dest
        elsif node.name == "pause_music_stream" && node.args.size <= 1
          return emit_native_call(NativeId::AudioPauseStream, [] of UInt8, allocator, instructions, dest)
        elsif node.name == "resume_music_stream" && node.args.size <= 1
          return emit_native_call(NativeId::AudioResumeStream, [] of UInt8, allocator, instructions, dest)
        elsif (node.name == "stop_music_stream" || node.name == "unload_music_stream") && node.args.size <= 1
          return emit_native_call(NativeId::AudioStopCDDA, [] of UInt8, allocator, instructions, dest)
        elsif node.name == "update_music_stream" && node.args.size <= 1
          instructions << Instruction.encode_load_nil(dest)
          return dest
        elsif node.name == "overlay_step"
          op_reg = emit_int32_const_reg(0, allocator, instructions)
          res_reg = emit_native_call(NativeId::OverlayCall, [op_reg], allocator, instructions, dest)
          allocator.free_temp(op_reg)
          return res_reg
        elsif node.name == "overlay_draw"
          op_reg = emit_int32_const_reg(1, allocator, instructions)
          res_reg = emit_native_call(NativeId::OverlayCall, [op_reg], allocator, instructions, dest)
          allocator.free_temp(op_reg)
          return res_reg
        elsif node.name == "overlay_active_id"
          op_reg = emit_int32_const_reg(2, allocator, instructions)
          res_reg = emit_native_call(NativeId::OverlayCall, [op_reg], allocator, instructions, dest)
          allocator.free_temp(op_reg)
          return res_reg
        elsif node.name == "overlay_loaded?"
          op_reg = emit_int32_const_reg(2, allocator, instructions)
          id_reg = emit_native_call(NativeId::OverlayCall, [op_reg], allocator, instructions)
          z_reg = emit_int32_const_reg(0, allocator, instructions)
          instructions << Instruction.encode_cmp(CompareSubOp::Ne, dest, id_reg, z_reg)
          allocator.free_temp(op_reg)
          allocator.free_temp(id_reg)
          allocator.free_temp(z_reg)
          return dest
        elsif node.name == "overlay_code_bytes"
          op_reg = emit_int32_const_reg(3, allocator, instructions)
          res_reg = emit_native_call(NativeId::OverlayCall, [op_reg], allocator, instructions, dest)
          allocator.free_temp(op_reg)
          return res_reg
        elsif node.name == "overlay_rodata_bytes"
          op_reg = emit_int32_const_reg(4, allocator, instructions)
          res_reg = emit_native_call(NativeId::OverlayCall, [op_reg], allocator, instructions, dest)
          allocator.free_temp(op_reg)
          return res_reg
        elsif (node.name == "texture_width" || node.name == "texture_height") && node.args.size == 1
          th_r = compile_texture_handle_arg(node.args[0], allocator, instructions, fn)
          op_r = emit_int32_const_reg(node.name == "texture_width" ? 1 : 2, allocator, instructions)
          res_r = emit_native_call(NativeId::TextureQuery, [th_r, op_r], allocator, instructions, dest)
          allocator.free_temp(th_r)
          allocator.free_temp(op_r)
          return res_r
        elsif node.name == "texture_valid?" && node.args.size == 1
          th_r = compile_texture_handle_arg(node.args[0], allocator, instructions, fn)
          op_r = emit_int32_const_reg(0, allocator, instructions)
          q_r = emit_native_call(NativeId::TextureQuery, [th_r, op_r], allocator, instructions)
          z_r = emit_int32_const_reg(0, allocator, instructions)
          instructions << Instruction.encode_cmp(CompareSubOp::Ne, dest, q_r, z_r)
          [th_r, op_r, q_r, z_r].each { |r| allocator.free_temp(r) }
          return dest
        elsif node.name == "vram_free_blocks" && node.args.empty?
          z_r = emit_int32_const_reg(0, allocator, instructions)
          op_r = emit_int32_const_reg(7, allocator, instructions)
          res_r = emit_native_call(NativeId::TextureQuery, [z_r, op_r], allocator, instructions, dest)
          allocator.free_temp(z_r)
          allocator.free_temp(op_r)
          return res_r
        elsif node.name == "vram_free_kb" && node.args.empty?
          z_r = emit_int32_const_reg(0, allocator, instructions)
          op_r = emit_int32_const_reg(7, allocator, instructions)
          blk_r = emit_native_call(NativeId::TextureQuery, [z_r, op_r], allocator, instructions)
          sh_r = emit_int32_const_reg(2, allocator, instructions)
          instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sra.value, dest, blk_r, sh_r)
          [z_r, op_r, blk_r, sh_r].each { |r| allocator.free_temp(r) }
          return dest
        end
      end

      if @in_main_loop
        if node.name == "exit" && (obj_str.empty? || obj_str == "Citrine")
          if @main_loop_exit_jumps.size > 0
            dest = allocator.alloc_temp
            j = instructions.size
            instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
            @main_loop_exit_jumps.last << j
            instructions << Instruction.encode_load_nil(dest)
            return dest
          end
        end
        if (node.name == "switch_context" || node.name == "set_vm_context") && (obj_str.empty? || obj_str == "Citrine")
          compile_error("Safety Error: Cannot switch context inside active main_loop! Exit the loop first.", node)
        end
        if (node.name == "context" || node.name == "vm_context" || node.name == "make_vm_context") && (obj_str.empty? || obj_str == "Citrine")
          compile_error("Compile Error: Context definitions cannot be placed inside main_loop.", node)
        end
        if active_ctx = @active_loop_context
          validate_context_subsystem_call(obj_str, node.name, active_ctx, node)
        end
      end

      if node.name == "loop" && node.obj.nil? && node.args.empty? && (loop_blk = node.block)
        instructions << Instruction.encode_load_nil(dest)
        brk_scope = BreakScope.new(dest, @unwind_stack.size)
        @break_scopes.push(brk_scope)
        loop_start = instructions.size
        b_reg = compile_block_body(loop_blk.body, allocator, instructions, fn)
        allocator.free_temp(b_reg)
        back_off = (loop_start - instructions.size - 1).to_i16
        instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, back_off)
        @break_scopes.pop
        end_pos = instructions.size
        brk_scope.jumps.each do |j_idx|
          instructions[j_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - j_idx - 1).to_i16)
        end
        return dest
      end

      recv_inferred = infer_expr_type(node.obj)
      is_collection_push = (node.name == "<<") && !user_type_defines_method?(node.obj, "<<") && (
        node.obj.is_a?(Crystal::ArrayLiteral) ||
        node.args.first?.is_a?(Crystal::StringLiteral) ||
        (recv_inferred.try { |rt| rt.starts_with?("Array") || rt.includes?("IO") || rt.includes?("Socket") } == true)
      )

      if node.name == "===" && node.obj && node.args.size == 1 && !user_type_defines_method?(node.obj, "===")
        if node.obj.is_a?(Crystal::RangeLiteral) || recv_inferred.try(&.starts_with?("Range"))
          inc_call = Crystal::Call.new(node.obj, "includes?", node.args)
          res = compile_node(inc_call, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, res, 0_u8)
          allocator.free_temp(res)
          return dest
        elsif recv_inferred == "Regex" || node.obj.is_a?(Crystal::RegexLiteral)
          m_call = Crystal::Call.new(node.obj, "matches?", node.args)
          res = compile_node(m_call, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, res, 0_u8)
          allocator.free_temp(res)
          return dest
        elsif node.obj.is_a?(Crystal::Path) && resolve_type_id(node.obj.to_s)
          isa_node = Crystal::IsA.new(node.args[0], node.obj.not_nil!)
          res = compile_node(isa_node, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, res, 0_u8)
          allocator.free_temp(res)
          return dest
        else
          l_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          r_reg = compile_node(node.args[0], allocator, instructions, fn)
          instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, l_reg, r_reg)
          allocator.free_temp(l_reg)
          allocator.free_temp(r_reg)
          return dest
        end
      end

      if node.name == "**" && node.obj && node.args.size == 1 && !user_type_defines_method?(node.obj, "**")
        right_type = infer_expr_type(node.args[0])
        l_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        r_reg = compile_node(node.args[0], allocator, instructions, fn)
        if is_float_type?(recv_inferred) || is_float_type?(right_type)
          unless is_float_type?(recv_inferred)
            conv_l = allocator.alloc_temp
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, conv_l, l_reg, 1_u8)
            allocator.free_temp(l_reg)
            l_reg = conv_l
          end
          if is_float_type?(right_type)
            conv_r = allocator.alloc_temp
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, conv_r, r_reg, 0_u8)
            allocator.free_temp(r_reg)
            r_reg = conv_r
          end
          seq_base = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, l_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, r_reg, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::MathPow))
          allocator.free_temp(seq_base)
          allocator.free_temp((seq_base + 1).to_u8)
        else
          # Exact 32-bit integer exponentiation by squaring
          base_acc = allocator.alloc_temp
          exp_acc = allocator.alloc_temp
          zero_r = allocator.alloc_temp
          one_r = allocator.alloc_temp
          cmp_r = allocator.alloc_temp
          bit_r = allocator.alloc_temp
          instructions << Instruction.encode_abc(Opcode::Move, base_acc, l_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, exp_acc, r_reg, 0_u8)
          instructions << Instruction.encode_load_int(zero_r, 0_u16)
          instructions << Instruction.encode_load_int(one_r, 1_u16)
          instructions << Instruction.encode_load_int(dest, 1_u16)
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cmp_r, exp_acc, zero_r)
          neg_j = instructions.size
          instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
          instructions << Instruction.encode_load_int(dest, 0_u16)
          neg_done_j = instructions.size
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
          instructions[neg_j] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - neg_j - 1).to_i16)

          pow_loop = instructions.size
          instructions << Instruction.encode_cmp(CompareSubOp::Gt, cmp_r, exp_acc, zero_r)
          pow_exit_j = instructions.size
          instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, bit_r, exp_acc, one_r)
          odd_skip_j = instructions.size
          instructions << Instruction.encode_jump_if_false(bit_r, 0_i16)
          instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, dest, dest, base_acc)
          instructions[odd_skip_j] = Instruction.encode_jump_if_false(bit_r, (instructions.size - odd_skip_j - 1).to_i16)
          instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, base_acc, base_acc, base_acc)
          instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Srl.value, exp_acc, exp_acc, one_r)
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, (pow_loop - instructions.size - 1).to_i16)
          instructions[pow_exit_j] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - pow_exit_j - 1).to_i16)
          instructions[neg_done_j] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - neg_done_j - 1).to_i16)
          [base_acc, exp_acc, zero_r, one_r, cmp_r, bit_r].each { |r| allocator.free_temp(r) }
        end
        allocator.free_temp(l_reg)
        allocator.free_temp(r_reg)
        return dest
      end

      if node.name == "<=>" && node.obj && node.args.size == 1 && !user_type_defines_method?(node.obj, "<=>")
        right_type = infer_expr_type(node.args[0])
        l_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        r_reg = compile_node(node.args[0], allocator, instructions, fn)
        if is_float_type?(recv_inferred) || is_float_type?(right_type)
          unless is_float_type?(recv_inferred)
            conv_l = allocator.alloc_temp
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, conv_l, l_reg, 1_u8)
            allocator.free_temp(l_reg)
            l_reg = conv_l
          end
          unless is_float_type?(right_type)
            conv_r = allocator.alloc_temp
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, conv_r, r_reg, 1_u8)
            allocator.free_temp(r_reg)
            r_reg = conv_r
          end
          diff_r = allocator.alloc_temp
          zero_r = allocator.alloc_temp
          lt_r = allocator.alloc_temp
          gt_r = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsub.value, diff_r, l_reg, r_reg)
          instructions << Instruction.encode_load_int(zero_r, 0_u16)
          instructions << Instruction.encode_cmp(CompareSubOp::Gt, gt_r, diff_r, zero_r)
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, lt_r, diff_r, zero_r)
          instructions << Instruction.encode_rrr(Opcode::Sub, SubSubOp::SubI32.value, dest, gt_r, lt_r)
          [diff_r, zero_r, lt_r, gt_r].each { |r| allocator.free_temp(r) }
        else
          seq_base = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, l_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, r_reg, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::SpaceshipCmp))
          allocator.free_temp(seq_base)
          allocator.free_temp((seq_base + 1).to_u8)
        end
        allocator.free_temp(l_reg)
        allocator.free_temp(r_reg)
        return dest
      end

      if ["+", "-", "*", "/", "//", "%", "tdiv", "remainder", "==", "!=", "<", "<=", ">", ">=", "&", "|", "^", "<<", ">>", "&*", "&+", "&-"].includes?(node.name) && node.obj && node.args.size == 1 && !is_collection_push && !user_type_defines_method?(node.obj, node.name)
        left_type = recv_inferred
        right_type = infer_expr_type(node.args[0])
        is_string_add = (node.name == "+") && (is_string_type?(left_type) || is_string_type?(right_type))

        if is_string_add
          left_reg = is_string_type?(left_type) ? compile_node(node.obj.not_nil!, allocator, instructions, fn) : compile_interpolated_piece(node.obj.not_nil!, allocator, instructions, fn)
          right_reg = is_string_type?(right_type) ? compile_node(node.args[0], allocator, instructions, fn) : compile_interpolated_piece(node.args[0], allocator, instructions, fn)
          seq_base = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, left_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, right_reg, 0_u8)
          instr_val = Instruction.call_native_raw(dest, seq_base, NativeId::StringConcat)
          instructions << Instruction.new(instr_val)
          allocator.free_temp(left_reg)
          allocator.free_temp(right_reg)
          allocator.free_temp(seq_base)
          allocator.free_temp((seq_base + 1).to_u8)
          return dest
        end

        if left_type == "Vector2" && ["+", "-", "*", "/"].includes?(node.name)
          v_left = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          case node.name
          when "+"
            v_right = compile_node(node.args[0], allocator, instructions, fn)
            instructions << Instruction.encode_rrr(Opcode::Vec2Math, Vec2MathSubOp::Add.value, dest, v_left, v_right)
            allocator.free_temp(v_right)
          when "-"
            v_right = compile_node(node.args[0], allocator, instructions, fn)
            instructions << Instruction.encode_rrr(Opcode::Vec2Math, Vec2MathSubOp::Sub.value, dest, v_left, v_right)
            allocator.free_temp(v_right)
          when "*"
            if right_type == "Vector2"
              v_right = compile_node(node.args[0], allocator, instructions, fn)
              instructions << Instruction.encode_rrr(Opcode::Vec2Math, Vec2MathSubOp::Mul.value, dest, v_left, v_right)
              allocator.free_temp(v_right)
            else
              sc_r = compile_gl_float32_arg(node.args[0], allocator, instructions, fn)
              instructions << Instruction.encode_rrr(Opcode::Vec2Math, Vec2MathSubOp::Scale.value, dest, v_left, sc_r)
              allocator.free_temp(sc_r)
            end
          else # "/"
            if right_type == "Vector2"
              v_right = compile_node(node.args[0], allocator, instructions, fn)
              instructions << Instruction.encode_rrr(Opcode::Vec2Math, Vec2MathSubOp::Div.value, dest, v_left, v_right)
              allocator.free_temp(v_right)
            else
              sc_r = compile_gl_float32_arg(node.args[0], allocator, instructions, fn)
              one_idx = add_constant(ConstValue.new(ConstType::Float32, float_val: 1.0_f32))
              one_r = allocator.alloc_temp
              inv_r = allocator.alloc_temp
              instructions << Instruction.encode_ab_imm(Opcode::LoadConst, one_r, one_idx.to_u16)
              instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fdiv.value, inv_r, one_r, sc_r)
              instructions << Instruction.encode_rrr(Opcode::Vec2Math, Vec2MathSubOp::Scale.value, dest, v_left, inv_r)
              [sc_r, one_r, inv_r].each { |r| allocator.free_temp(r) }
            end
          end
          allocator.free_temp(v_left)
          return dest
        end

        if (node.name == "+" || node.name == "-") && left_type && left_type.starts_with?("Pointer")
          ptr_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          rhs_reg = compile_node(node.args[0], allocator, instructions, fn)
          stride = pointer_element_stride(left_type)
          if node.name == "-" && right_type && right_type.starts_with?("Pointer")
            diff_reg = allocator.alloc_temp
            instructions << Instruction.encode_rrr(Opcode::Sub, SubSubOp::SubI32.value, diff_reg, ptr_reg, rhs_reg)
            if stride == 1
              instructions << Instruction.encode_abc(Opcode::Move, dest, diff_reg, 0_u8)
            else
              st_reg = allocator.alloc_temp
              instructions << Instruction.encode_load_int(st_reg, stride.to_u16)
              instructions << Instruction.encode_rrr(Opcode::DivMod, DivModSubOp::DivS32.value, dest, diff_reg, st_reg)
              allocator.free_temp(st_reg)
            end
            allocator.free_temp(diff_reg)
          else
            delta_reg = if stride == 1
                          rhs_reg
                        else
                          dr = allocator.alloc_temp
                          st_reg = allocator.alloc_temp
                          instructions << Instruction.encode_load_int(st_reg, stride.to_u16)
                          instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, dr, rhs_reg, st_reg)
                          allocator.free_temp(st_reg)
                          dr
                        end
            p_op = node.name == "+" ? Opcode::Add : Opcode::Sub
            p_sub = node.name == "+" ? AddSubOp::AddI32.value : SubSubOp::SubI32.value
            instructions << Instruction.encode_rrr(p_op, p_sub, dest, ptr_reg, delta_reg)
            allocator.free_temp(delta_reg) if delta_reg != rhs_reg
          end
          allocator.free_temp(ptr_reg)
          allocator.free_temp(rhs_reg)
          return dest
        end

        if (node.name == "/" || node.name == "//" || node.name == "%" || node.name == "tdiv" || node.name == "remainder") && node.args[0].is_a?(Crystal::NumberLiteral)
          num_str = node.args[0].as(Crystal::NumberLiteral).value
          if num_str == "0" || num_str == "0.0" || num_str == "0.0_f32"
            compile_error("Division by zero is undefined", node)
          end
        end

        left_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        right_reg = compile_node(node.args[0], allocator, instructions, fn)

        if (node.name == "==" || node.name == "!=")
          if is_nilable_int_type?(left_type) && (node.args[0].is_a?(Crystal::NilLiteral) || right_type == "Nil")
            instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, right_reg, 0x8000_u16)
          elsif is_nilable_int_type?(right_type) && (node.obj.is_a?(Crystal::NilLiteral) || left_type == "Nil")
            instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, left_reg, 0x8000_u16)
          end
        end

        # Single-precision IEEE-754 COP1 Float32 arithmetic & relational comparisons
        if (is_float_type?(left_type) || is_float_type?(right_type)) && ["+", "-", "*", "/", "//", "%", "==", "!=", "<", "<=", ">", ">="].includes?(node.name)
          if !is_float_type?(left_type)
            conv_l = allocator.alloc_temp
            if is_ambiguous_number_type?(left_type)
              emit_number_to_float32(conv_l, left_reg, allocator, instructions)
            else
              instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, conv_l, left_reg, 1_u8)
            end
            allocator.free_temp(left_reg)
            left_reg = conv_l
          end
          if !is_float_type?(right_type)
            conv_r = allocator.alloc_temp
            if is_ambiguous_number_type?(right_type)
              emit_number_to_float32(conv_r, right_reg, allocator, instructions)
            else
              instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, conv_r, right_reg, 1_u8)
            end
            allocator.free_temp(right_reg)
            right_reg = conv_r
          end

          case node.name
          when "+"
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fadd.value, dest, left_reg, right_reg)
          when "-"
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsub.value, dest, left_reg, right_reg)
          when "*"
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fmul.value, dest, left_reg, right_reg)
          when "/"
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fdiv.value, dest, left_reg, right_reg)
          when "//"
            q_reg = allocator.alloc_temp
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fdiv.value, q_reg, left_reg, right_reg)
            emit_float32_floor(dest, q_reg, allocator, instructions)
            allocator.free_temp(q_reg)
          when "%"
            q_reg = allocator.alloc_temp
            fl_reg = allocator.alloc_temp
            prod_reg = allocator.alloc_temp
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fdiv.value, q_reg, left_reg, right_reg)
            emit_float32_floor(fl_reg, q_reg, allocator, instructions)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fmul.value, prod_reg, fl_reg, right_reg)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsub.value, dest, left_reg, prod_reg)
            allocator.free_temp(q_reg)
            allocator.free_temp(fl_reg)
            allocator.free_temp(prod_reg)
          else
            # Relational float compare via normalized COP1 difference (diff = left -_f right; -0.0 flushed to +0.0)
            diff_reg = allocator.alloc_temp
            zero_reg = allocator.alloc_temp
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsub.value, diff_reg, left_reg, right_reg)
            instructions << Instruction.encode_load_int(zero_reg, 0_u16)
            cmp_sub = case node.name
                      when "==" then CompareSubOp::Eq
                      when "!=" then CompareSubOp::Ne
                      when "<"  then CompareSubOp::Lt
                      when "<=" then CompareSubOp::Le
                      when ">"  then CompareSubOp::Gt
                      else           CompareSubOp::Ge
                      end
            instructions << Instruction.encode_cmp(cmp_sub, dest, diff_reg, zero_reg)
            allocator.free_temp(diff_reg)
            allocator.free_temp(zero_reg)
          end
          allocator.free_temp(left_reg)
          allocator.free_temp(right_reg)
          return dest
        end

        lhs_unsigned = is_unsigned_int_type?(left_type)
        cmp_unsigned = lhs_unsigned || is_unsigned_int_type?(right_type) ||
                       left_type.try(&.starts_with?("Pointer")) == true ||
                       right_type.try(&.starts_with?("Pointer")) == true

        if cmp_unsigned && ["<", "<=", ">", ">="].includes?(node.name)
          bias_r = allocator.alloc_temp
          ul_r = allocator.alloc_temp
          ur_r = allocator.alloc_temp
          instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, bias_r, 0x8000_u16)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Xor.value, ul_r, left_reg, bias_r)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Xor.value, ur_r, right_reg, bias_r)
          cmp_op = case node.name
                   when "<"  then CompareSubOp::Lt.value
                   when "<=" then CompareSubOp::Le.value
                   when ">"  then CompareSubOp::Gt.value
                   else           CompareSubOp::Ge.value
                   end
          instructions << Instruction.encode_rrr(Opcode::Compare, cmp_op, dest, ul_r, ur_r)
          [bias_r, ul_r, ur_r, left_reg, right_reg].each { |r| allocator.free_temp(r) }
          return dest
        end

        op, subop = case node.name
                    when "+", "&+"   then {Opcode::Add, AddSubOp::AddI32.value}
                    when "-", "&-"   then {Opcode::Sub, SubSubOp::SubI32.value}
                    when "*", "&*"   then {Opcode::Mul, MulSubOp::MulLo.value}
                    when "/", "//"   then {Opcode::DivMod, lhs_unsigned ? DivModSubOp::DivU32.value : DivModSubOp::DivS32.value}
                    when "%"         then {Opcode::DivMod, lhs_unsigned ? DivModSubOp::ModU32.value : DivModSubOp::ModS32.value}
                    when "tdiv"      then {Opcode::DivMod, lhs_unsigned ? DivModSubOp::DivU32.value : DivModSubOp::TdivS32.value}
                    when "remainder" then {Opcode::DivMod, lhs_unsigned ? DivModSubOp::ModU32.value : DivModSubOp::TremS32.value}
                    when "&"         then {Opcode::Bitwise, BitwiseSubOp::And.value}
                    when "|"         then {Opcode::Bitwise, BitwiseSubOp::Or.value}
                    when "^"         then {Opcode::Bitwise, BitwiseSubOp::Xor.value}
                    when "<<"        then {Opcode::Shift, ShiftSubOp::Sll.value}
                    when ">>"        then {Opcode::Shift, lhs_unsigned ? ShiftSubOp::Srl.value : ShiftSubOp::Sra.value}
                    when "=="        then {Opcode::Compare, CompareSubOp::Eq.value}
                    when "!="        then {Opcode::Compare, CompareSubOp::Ne.value}
                    when "<"         then {Opcode::Compare, CompareSubOp::Lt.value}
                    when "<="        then {Opcode::Compare, CompareSubOp::Le.value}
                    when ">"         then {Opcode::Compare, CompareSubOp::Gt.value}
                    when ">="        then {Opcode::Compare, CompareSubOp::Ge.value}
                    else                  {Opcode::Add, AddSubOp::AddI32.value}
                    end
        instructions << Instruction.encode_rrr(op, subop, dest, left_reg, right_reg)
        allocator.free_temp(left_reg)
        allocator.free_temp(right_reg)
        return dest
      elsif node.name == "!" && node.obj && node.args.empty?
        inner_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        if is_always_truthy_type?(recv_inferred)
          allocator.free_temp(inner_reg)
          instructions << Instruction.encode_load_bool(dest, false)
          return dest
        end
        false_reg = allocator.alloc_temp
        if is_nilable_int_type?(recv_inferred)
          instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, false_reg, 0x8000_u16)
        else
          instructions << Instruction.encode_load_bool(false_reg, false)
        end
        instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, inner_reg, false_reg)
        allocator.free_temp(inner_reg)
        allocator.free_temp(false_reg)
        return dest
      elsif ["even?", "odd?", "zero?", "positive?", "negative?", "sign"].includes?(node.name) && node.obj && node.args.empty? && !user_type_defines_method?(node.obj, node.name)
        val_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        if is_float_type?(recv_inferred)
          zero_r = allocator.alloc_temp
          diff_r = allocator.alloc_temp
          instructions << Instruction.encode_load_int(zero_r, 0_u16)
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsub.value, diff_r, val_reg, zero_r)
          case node.name
          when "zero?"     then instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, diff_r, zero_r)
          when "positive?" then instructions << Instruction.encode_cmp(CompareSubOp::Gt, dest, diff_r, zero_r)
          when "negative?" then instructions << Instruction.encode_cmp(CompareSubOp::Lt, dest, diff_r, zero_r)
          when "sign"
            gt_r = allocator.alloc_temp
            lt_r = allocator.alloc_temp
            instructions << Instruction.encode_cmp(CompareSubOp::Gt, gt_r, diff_r, zero_r)
            instructions << Instruction.encode_cmp(CompareSubOp::Lt, lt_r, diff_r, zero_r)
            instructions << Instruction.encode_rrr(Opcode::Sub, SubSubOp::SubI32.value, dest, gt_r, lt_r)
            allocator.free_temp(gt_r)
            allocator.free_temp(lt_r)
          else
            instructions << Instruction.encode_load_bool(dest, false)
          end
          allocator.free_temp(zero_r)
          allocator.free_temp(diff_r)
        else
          zero_r = allocator.alloc_temp
          instructions << Instruction.encode_load_int(zero_r, 0_u16)
          case node.name
          when "even?"
            one_r = allocator.alloc_temp
            bit_r = allocator.alloc_temp
            instructions << Instruction.encode_load_int(one_r, 1_u16)
            instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, bit_r, val_reg, one_r)
            instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, bit_r, zero_r)
            allocator.free_temp(one_r)
            allocator.free_temp(bit_r)
          when "odd?"
            one_r = allocator.alloc_temp
            instructions << Instruction.encode_load_int(one_r, 1_u16)
            instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, dest, val_reg, one_r)
            allocator.free_temp(one_r)
          when "zero?"
            instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, val_reg, zero_r)
          when "positive?"
            instructions << Instruction.encode_cmp(CompareSubOp::Gt, dest, val_reg, zero_r)
          when "negative?"
            instructions << Instruction.encode_cmp(CompareSubOp::Lt, dest, val_reg, zero_r)
          when "sign"
            gt_r = allocator.alloc_temp
            lt_r = allocator.alloc_temp
            instructions << Instruction.encode_cmp(CompareSubOp::Gt, gt_r, val_reg, zero_r)
            instructions << Instruction.encode_cmp(CompareSubOp::Lt, lt_r, val_reg, zero_r)
            instructions << Instruction.encode_rrr(Opcode::Sub, SubSubOp::SubI32.value, dest, gt_r, lt_r)
            allocator.free_temp(gt_r)
            allocator.free_temp(lt_r)
          end
          allocator.free_temp(zero_r)
        end
        allocator.free_temp(val_reg)
        return dest
      elsif node.name == "nil?" && node.obj
        obj_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        nil_reg = allocator.alloc_temp
        if is_nilable_int_type?(recv_inferred)
          instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, nil_reg, 0x8000_u16)
        else
          instructions << Instruction.encode_load_nil(nil_reg)
        end
        instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, obj_reg, nil_reg)
        allocator.free_temp(obj_reg)
        allocator.free_temp(nil_reg)
        return dest
      elsif node.name == "not_nil!" && node.obj
        obj_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        instructions << Instruction.encode_abc(Opcode::Move, dest, obj_reg, 0_u8)
        allocator.free_temp(obj_reg)
        return dest
      elsif node.name == "-" && node.obj && node.args.empty? && !user_type_defines_method?(node.obj, "-")
        inner_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        if is_float_type?(recv_inferred)
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fneg.value, dest, inner_reg, 0_u8)
        else
          instructions << Instruction.encode_rrr(Opcode::Sub, SubSubOp::NegI32.value, dest, inner_reg, 0_u8)
        end
        allocator.free_temp(inner_reg)
        return dest
      elsif node.name == "+" && node.obj && node.args.empty? && !user_type_defines_method?(node.obj, "+")
        inner_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        instructions << Instruction.encode_abc(Opcode::Move, dest, inner_reg, 0_u8)
        allocator.free_temp(inner_reg)
        return dest
      elsif node.name == "abs" && node.obj && node.args.empty? && !user_type_defines_method?(node.obj, "abs")
        inner_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        if is_float_type?(recv_inferred)
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fabs.value, dest, inner_reg, 0_u8)
        else
          instructions << Instruction.encode_abc(Opcode::Move, dest, inner_reg, 0_u8)
          zero_reg = allocator.alloc_temp
          cmp_reg = allocator.alloc_temp
          instructions << Instruction.encode_load_int(zero_reg, 0_u16)
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cmp_reg, dest, zero_reg)
          skip_j = instructions.size
          instructions << Instruction.encode_jump_if_false(cmp_reg, 0_i16)
          instructions << Instruction.encode_rrr(Opcode::Sub, SubSubOp::NegI32.value, dest, dest, 0_u8)
          instructions[skip_j] = Instruction.encode_jump_if_false(cmp_reg, (instructions.size - skip_j - 1).to_i16)
          allocator.free_temp(zero_reg)
          allocator.free_temp(cmp_reg)
        end
        allocator.free_temp(inner_reg)
        return dest
      elsif ["round", "floor", "ceil", "trunc"].includes?(node.name) && node.obj && node.args.empty? && !user_type_defines_method?(node.obj, node.name)
        inner_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        if is_float_type?(recv_inferred)
          case node.name
          when "trunc"
            int_r = allocator.alloc_temp
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, int_r, inner_reg, 0_u8)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, dest, int_r, 1_u8)
            allocator.free_temp(int_r)
          when "round"
            half_c = add_constant(ConstValue.new(ConstType::Float32, float_val: 0.5_f32))
            half_r = allocator.alloc_temp
            zero_r = allocator.alloc_temp
            diff_r = allocator.alloc_temp
            cmp_r = allocator.alloc_temp
            adj_r = allocator.alloc_temp
            int_r = allocator.alloc_temp
            instructions << Instruction.encode_ab_imm(Opcode::LoadConst, half_r, half_c.to_u16)
            instructions << Instruction.encode_load_int(zero_r, 0_u16)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsub.value, diff_r, inner_reg, zero_r)
            instructions << Instruction.encode_cmp(CompareSubOp::Lt, cmp_r, diff_r, zero_r)
            j_pos = instructions.size
            instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsub.value, adj_r, inner_reg, half_r)
            j_done = instructions.size
            instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
            instructions[j_pos] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - j_pos - 1).to_i16)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fadd.value, adj_r, inner_reg, half_r)
            instructions[j_done] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - j_done - 1).to_i16)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, int_r, adj_r, 0_u8)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, dest, int_r, 1_u8)
            [half_r, zero_r, diff_r, cmp_r, adj_r, int_r].each { |r| allocator.free_temp(r) }
          when "floor", "ceil"
            one_c = add_constant(ConstValue.new(ConstType::Float32, float_val: 1.0_f32))
            one_r = allocator.alloc_temp
            zero_r = allocator.alloc_temp
            int_r = allocator.alloc_temp
            diff_r = allocator.alloc_temp
            cmp_r = allocator.alloc_temp
            instructions << Instruction.encode_ab_imm(Opcode::LoadConst, one_r, one_c.to_u16)
            instructions << Instruction.encode_load_int(zero_r, 0_u16)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, int_r, inner_reg, 0_u8)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, dest, int_r, 1_u8)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsub.value, diff_r, inner_reg, dest)
            if node.name == "floor"
              instructions << Instruction.encode_cmp(CompareSubOp::Lt, cmp_r, diff_r, zero_r)
              j_ok = instructions.size
              instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
              instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsub.value, dest, dest, one_r)
              instructions[j_ok] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - j_ok - 1).to_i16)
            else
              instructions << Instruction.encode_cmp(CompareSubOp::Gt, cmp_r, diff_r, zero_r)
              j_ok = instructions.size
              instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
              instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fadd.value, dest, dest, one_r)
              instructions[j_ok] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - j_ok - 1).to_i16)
            end
            [one_r, zero_r, int_r, diff_r, cmp_r].each { |r| allocator.free_temp(r) }
          end
        else
          instructions << Instruction.encode_abc(Opcode::Move, dest, inner_reg, 0_u8)
        end
        allocator.free_temp(inner_reg)
        return dest
      elsif (obj_str == "Math" || obj_str == "Citrine::Math") && ["sqrt", "sin", "cos", "tan", "abs"].includes?(node.name) && node.args.size == 1
        arg_t = infer_expr_type(node.args[0])
        arg_reg = compile_node(node.args[0], allocator, instructions, fn)
        if node.name == "abs" && !is_float_type?(arg_t)
          instructions << Instruction.encode_abc(Opcode::Move, dest, arg_reg, 0_u8)
          zero_reg = allocator.alloc_temp
          cmp_reg = allocator.alloc_temp
          instructions << Instruction.encode_load_int(zero_reg, 0_u16)
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cmp_reg, dest, zero_reg)
          skip_j = instructions.size
          instructions << Instruction.encode_jump_if_false(cmp_reg, 0_i16)
          instructions << Instruction.encode_rrr(Opcode::Sub, SubSubOp::NegI32.value, dest, dest, 0_u8)
          instructions[skip_j] = Instruction.encode_jump_if_false(cmp_reg, (instructions.size - skip_j - 1).to_i16)
          allocator.free_temp(zero_reg)
          allocator.free_temp(cmp_reg)
          allocator.free_temp(arg_reg)
          return dest
        end
        unless is_float_type?(arg_t)
          conv = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, conv, arg_reg, 1_u8)
          allocator.free_temp(arg_reg)
          arg_reg = conv
        end
        case node.name
        when "sqrt"
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsqrt.value, dest, arg_reg, 0_u8)
        when "abs"
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fabs.value, dest, arg_reg, 0_u8)
        when "sin"
          instr_val = Instruction.call_native_raw(dest, arg_reg, NativeId.from_value(205_u16))
          instructions << Instruction.new(instr_val)
        when "cos"
          instr_val = Instruction.call_native_raw(dest, arg_reg, NativeId.from_value(206_u16))
          instructions << Instruction.new(instr_val)
        when "tan"
          instr_val = Instruction.call_native_raw(dest, arg_reg, NativeId::MathTan)
          instructions << Instruction.new(instr_val)
        end
        allocator.free_temp(arg_reg)
        return dest
      elsif (obj_str == "Math" || obj_str == "Citrine::Math") && ["atan2", "hypot", "min", "max"].includes?(node.name) && node.args.size == 2
        t0 = infer_expr_type(node.args[0])
        t1 = infer_expr_type(node.args[1])
        r0 = compile_node(node.args[0], allocator, instructions, fn)
        r1 = compile_node(node.args[1], allocator, instructions, fn)
        if node.name == "min" || node.name == "max"
          is_flt = is_float_type?(t0) || is_float_type?(t1)
          if is_flt
            unless is_float_type?(t0)
              c0 = allocator.alloc_temp
              instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, c0, r0, 1_u8)
              allocator.free_temp(r0)
              r0 = c0
            end
            unless is_float_type?(t1)
              c1 = allocator.alloc_temp
              instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, c1, r1, 1_u8)
              allocator.free_temp(r1)
              r1 = c1
            end
            diff_r = allocator.alloc_temp
            zero_r = allocator.alloc_temp
            cmp_r = allocator.alloc_temp
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsub.value, diff_r, r0, r1)
            instructions << Instruction.encode_load_int(zero_r, 0_u16)
            instructions << Instruction.encode_cmp(node.name == "min" ? CompareSubOp::Le : CompareSubOp::Ge, cmp_r, diff_r, zero_r)
            instructions << Instruction.encode_abc(Opcode::Move, dest, r0, 0_u8)
            j_keep = instructions.size
            instructions << Instruction.encode_jump_if_true(cmp_r, 0_i16)
            instructions << Instruction.encode_abc(Opcode::Move, dest, r1, 0_u8)
            instructions[j_keep] = Instruction.encode_jump_if_true(cmp_r, (instructions.size - j_keep - 1).to_i16)
            [diff_r, zero_r, cmp_r].each { |r| allocator.free_temp(r) }
          else
            cmp_r = allocator.alloc_temp
            instructions << Instruction.encode_cmp(node.name == "min" ? CompareSubOp::Le : CompareSubOp::Ge, cmp_r, r0, r1)
            instructions << Instruction.encode_abc(Opcode::Move, dest, r0, 0_u8)
            j_keep = instructions.size
            instructions << Instruction.encode_jump_if_true(cmp_r, 0_i16)
            instructions << Instruction.encode_abc(Opcode::Move, dest, r1, 0_u8)
            instructions[j_keep] = Instruction.encode_jump_if_true(cmp_r, (instructions.size - j_keep - 1).to_i16)
            allocator.free_temp(cmp_r)
          end
          allocator.free_temp(r0)
          allocator.free_temp(r1)
          return dest
        end

        unless is_float_type?(t0)
          c0 = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, c0, r0, 1_u8)
          allocator.free_temp(r0)
          r0 = c0
        end
        unless is_float_type?(t1)
          c1 = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, c1, r1, 1_u8)
          allocator.free_temp(r1)
          r1 = c1
        end
        if node.name == "atan2"
          seq_base = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, r0, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, r1, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::MathAtan2))
          allocator.free_temp(seq_base)
          allocator.free_temp((seq_base + 1).to_u8)
        else # hypot
          sq0 = allocator.alloc_temp
          sq1 = allocator.alloc_temp
          sum_r = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fmul.value, sq0, r0, r0)
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fmul.value, sq1, r1, r1)
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fadd.value, sum_r, sq0, sq1)
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsqrt.value, dest, sum_r, 0_u8)
          [sq0, sq1, sum_r].each { |r| allocator.free_temp(r) }
        end
        allocator.free_temp(r0)
        allocator.free_temp(r1)
        return dest
      elsif node.name == "~" && node.obj && node.args.empty? && !user_type_defines_method?(node.obj, "~")
        inner_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Nor.value, dest, inner_reg, inner_reg)
        allocator.free_temp(inner_reg)
        return dest
      elsif node.name == "clamp" && node.obj && node.args.size == 2
        val_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        min_reg = compile_node(node.args[0], allocator, instructions, fn)
        max_reg = compile_node(node.args[1], allocator, instructions, fn)
        is_flt_clamp = is_float_type?(recv_inferred) || is_float_type?(infer_expr_type(node.args[0]))

        if is_flt_clamp && !is_float_type?(recv_inferred)
          if is_ambiguous_number_type?(recv_inferred)
            emit_number_to_float32(dest, val_reg, allocator, instructions)
          else
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, dest, val_reg, 1_u8)
          end
        else
          instructions << Instruction.encode_abc(Opcode::Move, dest, val_reg, 0_u8)
        end

        cmp_reg = allocator.alloc_temp
        if is_flt_clamp
          diff_reg = allocator.alloc_temp
          zero_reg = allocator.alloc_temp
          instructions << Instruction.encode_load_int(zero_reg, 0_u16)
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsub.value, diff_reg, dest, min_reg)
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cmp_reg, diff_reg, zero_reg)
          skip_min_j = instructions.size
          instructions << Instruction.encode_jump_if_false(cmp_reg, 0_i16)
          instructions << Instruction.encode_abc(Opcode::Move, dest, min_reg, 0_u8)
          instructions[skip_min_j] = Instruction.encode_jump_if_false(cmp_reg, (instructions.size - skip_min_j - 1).to_i16)

          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsub.value, diff_reg, dest, max_reg)
          instructions << Instruction.encode_cmp(CompareSubOp::Gt, cmp_reg, diff_reg, zero_reg)
          skip_max_j = instructions.size
          instructions << Instruction.encode_jump_if_false(cmp_reg, 0_i16)
          instructions << Instruction.encode_abc(Opcode::Move, dest, max_reg, 0_u8)
          instructions[skip_max_j] = Instruction.encode_jump_if_false(cmp_reg, (instructions.size - skip_max_j - 1).to_i16)
          allocator.free_temp(diff_reg)
          allocator.free_temp(zero_reg)
        else
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cmp_reg, dest, min_reg)
          skip_min_j = instructions.size
          instructions << Instruction.encode_jump_if_false(cmp_reg, 0_i16)
          instructions << Instruction.encode_abc(Opcode::Move, dest, min_reg, 0_u8)
          instructions[skip_min_j] = Instruction.encode_jump_if_false(cmp_reg, (instructions.size - skip_min_j - 1).to_i16)

          instructions << Instruction.encode_cmp(CompareSubOp::Gt, cmp_reg, dest, max_reg)
          skip_max_j = instructions.size
          instructions << Instruction.encode_jump_if_false(cmp_reg, 0_i16)
          instructions << Instruction.encode_abc(Opcode::Move, dest, max_reg, 0_u8)
          instructions[skip_max_j] = Instruction.encode_jump_if_false(cmp_reg, (instructions.size - skip_max_j - 1).to_i16)
        end

        allocator.free_temp(cmp_reg)
        allocator.free_temp(max_reg)
        allocator.free_temp(min_reg)
        allocator.free_temp(val_reg)
        return dest
      end

      # Float32.from_bits(u32) / val.unsafe_as(Float32) / val.unsafe_as(Int32 | UInt32)
      if ((obj_str == "Float32" || obj_str == "Float") && node.name == "from_bits" && node.args.size == 1) ||
         (node.name == "unsafe_as" && node.obj && node.args.size == 1)
        src_expr = node.name == "unsafe_as" ? node.obj.not_nil! : node.args[0]
        src_reg = compile_node(src_expr, allocator, instructions, fn)
        instructions << Instruction.encode_abc(Opcode::Move, dest, src_reg, 0_u8)
        allocator.free_temp(src_reg)
        return dest
      end

      # Number & String conversions: .to_i, .to_i32, .to_i32!, .to_i64, .to_u8, .to_u16, .to_u32, .to_u32!, .to_u64, .to_f, .to_f32, .to_f64
      if ["to_i", "to_i!", "to_i8", "to_i8!", "to_i16", "to_i16!", "to_i32", "to_i32!", "to_i64", "to_i64!", "to_u8", "to_u8!", "to_u16", "to_u16!", "to_u32", "to_u32!", "to_u64", "to_u64!", "to_f", "to_f32", "to_f64"].includes?(node.name) && node.obj && node.args.empty? && !user_type_defines_method?(node.obj, node.name)
        obj_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        want_float = ["to_f", "to_f32", "to_f64"].includes?(node.name)
        conv_op = want_float ? NativeId::StringToF : NativeId::StringToI
        if is_string_type?(recv_inferred) || recv_inferred == "String?"
          seq_base = allocator.alloc_contiguous(1)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, obj_reg, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, conv_op))
          allocator.free_temp(seq_base)
        elsif recv_inferred.nil? || recv_inferred == "Object" || recv_inferred == "Value"
          # Polymorphic runtime check: if receiver is a String pointer (.rodata / Heap / Scratch / SPRAM),
          # parse via StringToI / StringToF; otherwise perform numeric conversion!
          is_str_r = allocator.alloc_temp
          seq_chk = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_chk, obj_reg, 0_u8)
          instructions << Instruction.encode_load_int((seq_chk + 1).to_u8, TypeKind::String.value)
          instructions << Instruction.new(Instruction.call_native_raw(is_str_r, seq_chk, NativeId::TypeIsA))
          allocator.free_temp(seq_chk)
          allocator.free_temp((seq_chk + 1).to_u8)

          j_not_str = instructions.size
          instructions << Instruction.encode_jump_if_false(is_str_r, 0_i16)
          allocator.free_temp(is_str_r)

          seq_s = allocator.alloc_contiguous(1)
          instructions << Instruction.encode_abc(Opcode::Move, seq_s, obj_reg, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq_s, conv_op))
          allocator.free_temp(seq_s)
          j_done = instructions.size
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)

          instructions[j_not_str] = Instruction.encode_jump_if_false(is_str_r, (instructions.size - j_not_str - 1).to_i16)
          if want_float
            emit_number_to_float32(dest, obj_reg, allocator, instructions)
          else
            emit_number_to_int32(dest, obj_reg, allocator, instructions)
          end
          instructions[j_done] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - j_done - 1).to_i16)
        elsif want_float
          if is_float_type?(recv_inferred)
            instructions << Instruction.encode_abc(Opcode::Move, dest, obj_reg, 0_u8)
          elsif is_ambiguous_number_type?(recv_inferred)
            emit_number_to_float32(dest, obj_reg, allocator, instructions)
          else
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, dest, obj_reg, 1_u8)
          end
        else
          if is_float_type?(recv_inferred)
            instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, dest, obj_reg, 0_u8)
          elsif is_ambiguous_number_type?(recv_inferred)
            emit_number_to_int32(dest, obj_reg, allocator, instructions)
          else
            instructions << Instruction.encode_abc(Opcode::Move, dest, obj_reg, 0_u8)
          end
          case node.name
          when "to_u8", "to_u8!"
            m_r = emit_int32_const_reg(0xFF, allocator, instructions)
            instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, dest, dest, m_r)
            allocator.free_temp(m_r)
          when "to_u16", "to_u16!"
            m_r = emit_int32_const_reg(0xFFFF, allocator, instructions)
            instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, dest, dest, m_r)
            allocator.free_temp(m_r)
          when "to_i8", "to_i8!"
            sh_r = emit_int32_const_reg(24, allocator, instructions)
            instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, dest, dest, sh_r)
            instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sra.value, dest, dest, sh_r)
            allocator.free_temp(sh_r)
          when "to_i16", "to_i16!"
            sh_r = emit_int32_const_reg(16, allocator, instructions)
            instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, dest, dest, sh_r)
            instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sra.value, dest, dest, sh_r)
            allocator.free_temp(sh_r)
          end
        end
        allocator.free_temp(obj_reg)
        return dest
      end

      # Main loop
      if node.name == "main_loop" && (obj_str.empty? || obj_str == "Citrine") && node.block
        loop_ret = compile_main_loop(node, allocator, instructions, fn)
        instructions << Instruction.encode_abc(Opcode::Move, dest, loop_ret, 0_u8)
        allocator.free_temp(loop_ret)
        return dest
      end

      # Scoped 2D Frame Block DSL: Citrine.draw_2d do |d| ... end / Citrine.draw do |d| ... end
      if (node.name == "draw_2d" || node.name == "draw") && (obj_str.empty? || obj_str == "Citrine") && (d_blk = node.block)
        cit_path = Crystal::Path.new(["Citrine"])
        d2d_path = Crystal::Path.new(["Citrine", "Draw2D"])
        bbody = d_blk.body.clone
        if b_arg = d_blk.args.first?
          bbody = bbody.transform(ModuleAliasSubstituter.new(b_arg.name, d2d_path))
        end
        begin_call = Crystal::Call.new(cit_path.clone, "begin_drawing")
        end_call = Crystal::Call.new(cit_path.clone, "end_drawing")
        guarded = Crystal::ExceptionHandler.new(bbody, nil, nil, end_call)
        seq_expr = Crystal::Expressions.new([begin_call.as(Crystal::ASTNode), guarded.as(Crystal::ASTNode)])
        res_r = compile_node(seq_expr, allocator, instructions, fn)
        instructions << Instruction.encode_abc(Opcode::Move, dest, res_r, 0_u8)
        allocator.free_temp(res_r)
        return dest
      end

      # Scoped 3D Frame Block DSL: Citrine.draw_3d(camera) do |d| ... end / Draw3D.mode(camera) do |d| ... end
      if ((node.name == "draw_3d" && (obj_str.empty? || obj_str == "Citrine")) ||
         (node.name == "mode" && (obj_str == "Draw3D" || obj_str == "Citrine::Draw3D"))) && (d3_blk = node.block)
        cit_path = Crystal::Path.new(["Citrine"])
        d3d_path = Crystal::Path.new(["Citrine", "Draw3D"])
        bbody = d3_blk.body.clone
        if b_arg = d3_blk.args.first?
          bbody = bbody.transform(ModuleAliasSubstituter.new(b_arg.name, d3d_path))
        end
        begin_args = node.args.empty? ? [] of Crystal::ASTNode : [node.args.first.clone.as(Crystal::ASTNode)]
        begin_3d = Crystal::Call.new(cit_path.clone, "begin_mode_3d", begin_args)
        end_3d = Crystal::Call.new(cit_path.clone, "end_mode_3d")
        guarded = Crystal::ExceptionHandler.new(bbody, nil, nil, end_3d)
        seq_expr = Crystal::Expressions.new([begin_3d.as(Crystal::ASTNode), guarded.as(Crystal::ASTNode)])
        res_r = compile_node(seq_expr, allocator, instructions, fn)
        instructions << Instruction.encode_abc(Opcode::Move, dest, res_r, 0_u8)
        allocator.free_temp(res_r)
        return dest
      end

      # Scoped Immediate-Mode GL Block DSL: Citrine.gl(mode) do |gl| ... end
      if node.name == "gl" && (obj_str.empty? || obj_str == "Citrine") && (g_blk = node.block)
        gl_path = Crystal::Path.new(["Citrine", "GL"])
        mode_arg = node.args.first? || Crystal::NumberLiteral.new(4)
        bbody = g_blk.body.clone
        if b_arg = g_blk.args.first?
          bbody = bbody.transform(ModuleAliasSubstituter.new(b_arg.name, gl_path))
        end
        begin_gl = Crystal::Call.new(gl_path.clone, "begin", [mode_arg.clone])
        end_gl = Crystal::Call.new(gl_path.clone, "end")
        guarded = Crystal::ExceptionHandler.new(bbody, nil, nil, end_gl)
        seq_expr = Crystal::Expressions.new([begin_gl.as(Crystal::ASTNode), guarded.as(Crystal::ASTNode)])
        res_r = compile_node(seq_expr, allocator, instructions, fn)
        instructions << Instruction.encode_abc(Opcode::Move, dest, res_r, 0_u8)
        allocator.free_temp(res_r)
        return dest
      end

      # Scoped GL.matrix / GL.triangles / GL.quads / GL.triangle_strip / GL.triangle_fan / GL.lines / GL.line_strip / GL.line_loop / GL.points blocks
      if (obj_str == "Citrine::GL" || obj_str == "GL") && (g_blk = node.block)
        gl_path = Crystal::Path.new(["Citrine", "GL"])
        bbody = g_blk.body.clone
        if b_arg = g_blk.args.first?
          bbody = bbody.transform(ModuleAliasSubstituter.new(b_arg.name, gl_path))
        end
        if node.name == "matrix"
          open_call = Crystal::Call.new(gl_path.clone, "push_matrix")
          close_call = Crystal::Call.new(gl_path.clone, "pop_matrix")
          guarded = Crystal::ExceptionHandler.new(bbody, nil, nil, close_call)
          seq_expr = Crystal::Expressions.new([open_call.as(Crystal::ASTNode), guarded.as(Crystal::ASTNode)])
          res_r = compile_node(seq_expr, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, res_r, 0_u8)
          allocator.free_temp(res_r)
          return dest
        else
          blk_mode : Int32? = case node.name
          when "points"         then 0
          when "lines"          then 1
          when "line_strip"     then 2
          when "line_loop"      then 3
          when "triangles"      then 4
          when "triangle_strip" then 5
          when "triangle_fan"   then 6
          when "quads"          then 7
          else                       nil
          end
          if m_val = blk_mode
            begin_gl = Crystal::Call.new(gl_path.clone, "begin", [Crystal::NumberLiteral.new(m_val).as(Crystal::ASTNode)])
            end_gl = Crystal::Call.new(gl_path.clone, "end")
            guarded = Crystal::ExceptionHandler.new(bbody, nil, nil, end_gl)
            seq_expr = Crystal::Expressions.new([begin_gl.as(Crystal::ASTNode), guarded.as(Crystal::ASTNode)])
            res_r = compile_node(seq_expr, allocator, instructions, fn)
            instructions << Instruction.encode_abc(Opcode::Move, dest, res_r, 0_u8)
            allocator.free_temp(res_r)
            return dest
          end
        end
      end

      # High-level PS2 GS & 3D GL state control helpers -> NativeId::GLStateControl (op, arg0, arg1)
      if (obj_str.empty? || obj_str == "Citrine") && node.name == "set_depth_mask" && node.args.size == 1
        op_r = emit_int32_const_reg(1, allocator, instructions)
        a0_r = compile_node(node.args[0], allocator, instructions, fn)
        a1_r = emit_int32_const_reg(0, allocator, instructions)
        res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
        [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
        return res_r
      end

      if (obj_str.empty? || obj_str == "Citrine") && node.name == "set_sound_volume" && node.args.size == 2
        id_r = compile_sound_handle_arg(node.args[0], allocator, instructions, fn)
        op_r = emit_int32_const_reg(2, allocator, instructions)
        vol_r = compile_node(node.args[1], allocator, instructions, fn)
        z_r = emit_int32_const_reg(0, allocator, instructions)
        res_r = emit_native_call(NativeId::SpuVoiceControl, [id_r, op_r, vol_r, z_r, z_r, z_r], allocator, instructions, dest)
        [id_r, op_r, vol_r, z_r].each { |r| allocator.free_temp(r) }
        return res_r
      end

      if (obj_str.empty? || obj_str == "Citrine") && node.name == "set_sound_pitch" && node.args.size == 2
        id_r = compile_sound_handle_arg(node.args[0], allocator, instructions, fn)
        op_r = emit_int32_const_reg(3, allocator, instructions)
        p_r = compile_gl_float32_arg(node.args[1], allocator, instructions, fn)
        z_r = emit_int32_const_reg(0, allocator, instructions)
        res_r = emit_native_call(NativeId::SpuVoiceControl, [id_r, op_r, p_r, z_r, z_r, z_r], allocator, instructions, dest)
        [id_r, op_r, p_r, z_r].each { |r| allocator.free_temp(r) }
        return res_r
      end

      if (obj_str.empty? || obj_str == "Citrine") && node.name == "pause_sounds" && node.args.empty?
        z_r = emit_int32_const_reg(0, allocator, instructions)
        op_r = emit_int32_const_reg(5, allocator, instructions)
        res_r = emit_native_call(NativeId::SpuVoiceControl, [z_r, op_r, z_r, z_r, z_r, z_r], allocator, instructions, dest)
        [z_r, op_r].each { |r| allocator.free_temp(r) }
        return res_r
      end

      if (obj_str.empty? || obj_str == "Citrine") && node.name == "resume_sounds" && node.args.size <= 1
        z_r = emit_int32_const_reg(0, allocator, instructions)
        op_r = emit_int32_const_reg(6, allocator, instructions)
        has_sc_r = emit_int32_const_reg(node.args.size == 1 ? 1 : 0, allocator, instructions)
        sc_r = node.args.size == 1 ? compile_node(node.args[0], allocator, instructions, fn) : emit_int32_const_reg(256, allocator, instructions)
        res_r = emit_native_call(NativeId::SpuVoiceControl, [z_r, op_r, z_r, z_r, has_sc_r, sc_r], allocator, instructions, dest)
        [z_r, op_r, has_sc_r, sc_r].each { |r| allocator.free_temp(r) }
        return res_r
      end

      if (obj_str.empty? || obj_str == "Citrine") && node.name == "stop_all_sounds" && node.args.empty?
        z_r = emit_int32_const_reg(0, allocator, instructions)
        op_r = emit_int32_const_reg(7, allocator, instructions)
        res_r = emit_native_call(NativeId::SpuVoiceControl, [z_r, op_r, z_r, z_r, z_r, z_r], allocator, instructions, dest)
        [z_r, op_r].each { |r| allocator.free_temp(r) }
        return res_r
      end

      if (obj_str.empty? || obj_str == "Citrine") && node.name == "voice_nax" && node.args.size == 1
        v_r = compile_node(node.args[0], allocator, instructions, fn)
        op_r = emit_int32_const_reg(8, allocator, instructions)
        z_r = emit_int32_const_reg(0, allocator, instructions)
        res_r = emit_native_call(NativeId::SpuVoiceControl, [v_r, op_r, z_r, z_r, z_r, z_r], allocator, instructions, dest)
        [v_r, op_r, z_r].each { |r| allocator.free_temp(r) }
        return res_r
      end

      if obj_str == "Citrine::GL" || obj_str == "GL"
        case node.name
        when "blend_mode"
          compile_error("GL.blend_mode requires 1 or 2 arguments: (mode[, fix])", node) if node.args.size < 1 || node.args.size > 2
          op_r = emit_int32_const_reg(8, allocator, instructions)
          m_r = compile_node(node.args[0], allocator, instructions, fn)
          f_r = node.args.size == 2 ? compile_node(node.args[1], allocator, instructions, fn) : emit_int32_const_reg(-1, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, m_r, f_r], allocator, instructions, dest)
          [op_r, m_r, f_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "blend_func_gs"
          compile_error("GL.blend_func_gs requires 4 or 5 arguments: (a, b, c, d[, fix])", node) if node.args.size != 4 && node.args.size != 5
          ra = compile_node(node.args[0], allocator, instructions, fn)
          rb = compile_node(node.args[1], allocator, instructions, fn)
          rc = compile_node(node.args[2], allocator, instructions, fn)
          rd = compile_node(node.args[3], allocator, instructions, fn)
          rf = node.args.size == 5 ? compile_node(node.args[4], allocator, instructions, fn) : emit_int32_const_reg(0x80, allocator, instructions)
          m3 = emit_int32_const_reg(3, allocator, instructions)
          s2 = emit_int32_const_reg(2, allocator, instructions)
          s4 = emit_int32_const_reg(4, allocator, instructions)
          s6 = emit_int32_const_reg(6, allocator, instructions)
          ta = allocator.alloc_temp; tb = allocator.alloc_temp; tc = allocator.alloc_temp; td = allocator.alloc_temp; abcd = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, ta, ra, m3)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, tb, rb, m3)
          instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, tb, tb, s2)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, tc, rc, m3)
          instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, tc, tc, s4)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, td, rd, m3)
          instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, td, td, s6)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, abcd, ta, tb)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, abcd, abcd, tc)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, abcd, abcd, td)
          op_r = emit_int32_const_reg(0, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, abcd, rf], allocator, instructions, dest)
          [ra, rb, rc, rd, rf, m3, s2, s4, s6, ta, tb, tc, td, abcd, op_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "depth_mask"
          compile_error("GL.depth_mask requires 1 argument: (writable)", node) if node.args.size != 1
          op_r = emit_int32_const_reg(1, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = emit_int32_const_reg(0, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "depth_test"
          compile_error("GL.depth_test requires 1 or 2 arguments: (enabled[, ztst])", node) if node.args.size < 1 || node.args.size > 2
          op_r = emit_int32_const_reg(2, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = node.args.size == 2 ? compile_node(node.args[1], allocator, instructions, fn) : emit_int32_const_reg(2, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "color_clamp"
          compile_error("GL.color_clamp requires 1 argument: (enabled)", node) if node.args.size != 1
          op_r = emit_int32_const_reg(3, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = emit_int32_const_reg(0, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "bind_texture"
          compile_error("GL.bind_texture requires 1 argument: (texture)", node) if node.args.size != 1
          op_r = emit_int32_const_reg(4, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = emit_int32_const_reg(0, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "unbind_texture"
          op_r = emit_int32_const_reg(4, allocator, instructions)
          a0_r = emit_int32_const_reg(0, allocator, instructions)
          a1_r = emit_int32_const_reg(0, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "shade_model"
          compile_error("GL.shade_model requires 1 argument: (smooth)", node) if node.args.size != 1
          op_r = emit_int32_const_reg(5, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = emit_int32_const_reg(0, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "cull_face"
          compile_error("GL.cull_face requires 1 argument: (mode)", node) if node.args.size != 1
          op_r = emit_int32_const_reg(6, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = emit_int32_const_reg(0, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "point_size"
          compile_error("GL.point_size requires 1 argument: (px)", node) if node.args.size != 1
          op_r = emit_int32_const_reg(7, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = emit_int32_const_reg(0, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "alpha_test"
          compile_error("GL.alpha_test requires 1 or 2 arguments: (enabled, aref = 16)", node) if node.args.size < 1 || node.args.size > 2
          op_r = emit_int32_const_reg(9, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = node.args.size == 2 ? compile_node(node.args[1], allocator, instructions, fn) : emit_int32_const_reg(16, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "tex_filter"
          compile_error("GL.tex_filter requires 1 argument: (bilinear)", node) if node.args.size != 1
          op_r = emit_int32_const_reg(10, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = emit_int32_const_reg(0, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "force_nearest_filter"
          compile_error("GL.force_nearest_filter requires 1 argument: (enabled)", node) if node.args.size != 1
          op_r = emit_int32_const_reg(14, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = emit_int32_const_reg(0, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "lighting"
          compile_error("GL.lighting requires 1 argument: (enabled)", node) if node.args.size != 1
          op_r = emit_int32_const_reg(17, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = emit_int32_const_reg(0, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "tex_wrap"
          compile_error("GL.tex_wrap requires 1 argument: (clamp)", node) if node.args.size != 1
          op_r = emit_int32_const_reg(11, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = emit_int32_const_reg(0, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "fog_enabled"
          compile_error("GL.fog_enabled requires 1 argument: (enabled)", node) if node.args.size != 1
          op_r = emit_int32_const_reg(15, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = emit_int32_const_reg(0, allocator, instructions)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "fog"
          compile_error("GL.fog requires 1 to 4 arguments: (enabled[, color, start_dist, end_dist])", node) if node.args.size < 1 || node.args.size > 4
          if node.args.size == 1
            op_e = emit_int32_const_reg(15, allocator, instructions)
            en_b = compile_node(node.args[0], allocator, instructions, fn)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            res_e = emit_native_call(NativeId::GLStateControl, [op_e, en_b, z_r], allocator, instructions, dest)
            [op_e, en_b, z_r].each { |r| allocator.free_temp(r) }
            return res_e
          end
          if node.args.size >= 4
            op_rng = emit_int32_const_reg(13, allocator, instructions)
            st_r = compile_gl_float32_arg(node.args[2], allocator, instructions, fn)
            en_r = compile_gl_float32_arg(node.args[3], allocator, instructions, fn)
            tmp_r = emit_native_call(NativeId::GLStateControl, [op_rng, st_r, en_r], allocator, instructions)
            [op_rng, st_r, en_r, tmp_r].each { |r| allocator.free_temp(r) }
          end
          op_r = emit_int32_const_reg(12, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = compile_node(node.args[1], allocator, instructions, fn)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "height_fog"
          compile_error("GL.height_fog requires 1 to 4 arguments: (enabled[, color, y_start, y_end])", node) if node.args.size < 1 || node.args.size > 4
          if node.args.size == 1
            op_e = emit_int32_const_reg(15, allocator, instructions)
            en_b = compile_node(node.args[0], allocator, instructions, fn)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            res_e = emit_native_call(NativeId::GLStateControl, [op_e, en_b, z_r], allocator, instructions, dest)
            [op_e, en_b, z_r].each { |r| allocator.free_temp(r) }
            return res_e
          end
          if node.args.size >= 4
            op_rng = emit_int32_const_reg(16, allocator, instructions)
            st_r = compile_gl_float32_arg(node.args[2], allocator, instructions, fn)
            en_r = compile_gl_float32_arg(node.args[3], allocator, instructions, fn)
            tmp_r = emit_native_call(NativeId::GLStateControl, [op_rng, st_r, en_r], allocator, instructions)
            [op_rng, st_r, en_r, tmp_r].each { |r| allocator.free_temp(r) }
          end
          op_r = emit_int32_const_reg(12, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = compile_node(node.args[1], allocator, instructions, fn)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "z_fog"
          compile_error("GL.z_fog requires 1 to 4 arguments: (enabled[, color, z_start, z_end])", node) if node.args.size < 1 || node.args.size > 4
          if node.args.size == 1
            op_e = emit_int32_const_reg(15, allocator, instructions)
            en_b = compile_node(node.args[0], allocator, instructions, fn)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            res_e = emit_native_call(NativeId::GLStateControl, [op_e, en_b, z_r], allocator, instructions, dest)
            [op_e, en_b, z_r].each { |r| allocator.free_temp(r) }
            return res_e
          end
          if node.args.size >= 4
            op_rng = emit_int32_const_reg(18, allocator, instructions)
            st_r = compile_gl_float32_arg(node.args[2], allocator, instructions, fn)
            en_r = compile_gl_float32_arg(node.args[3], allocator, instructions, fn)
            tmp_r = emit_native_call(NativeId::GLStateControl, [op_rng, st_r, en_r], allocator, instructions)
            [op_rng, st_r, en_r, tmp_r].each { |r| allocator.free_temp(r) }
          end
          op_r = emit_int32_const_reg(12, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = compile_node(node.args[1], allocator, instructions, fn)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "exp_fog", "exp2_fog"
          compile_error("GL.#{node.name} requires 1 to 3 arguments: (enabled[, color, density])", node) if node.args.size < 1 || node.args.size > 3
          if node.args.size == 1
            op_e = emit_int32_const_reg(15, allocator, instructions)
            en_b = compile_node(node.args[0], allocator, instructions, fn)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            res_e = emit_native_call(NativeId::GLStateControl, [op_e, en_b, z_r], allocator, instructions, dest)
            [op_e, en_b, z_r].each { |r| allocator.free_temp(r) }
            return res_e
          end
          is_exp2 = node.name == "exp2_fog" ? 1 : 0
          op_exp = emit_int32_const_reg(19, allocator, instructions)
          dens_r = if node.args.size >= 3
                     compile_gl_float32_arg(node.args[2], allocator, instructions, fn)
                   else
                     c_idx = add_constant(ConstValue.new(ConstType::Float32, float_val: 0.06_f64))
                     dr = allocator.alloc_temp
                     instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dr, c_idx.to_u16)
                     dr
                   end
          sub_r = emit_int32_const_reg(is_exp2, allocator, instructions)
          tmp_r = emit_native_call(NativeId::GLStateControl, [op_exp, dens_r, sub_r], allocator, instructions)
          [op_exp, dens_r, sub_r, tmp_r].each { |r| allocator.free_temp(r) }
          op_r = emit_int32_const_reg(12, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = compile_node(node.args[1], allocator, instructions, fn)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        when "layered_fog"
          compile_error("GL.layered_fog requires 1 or 6 arguments: (enabled[, color, z_start, z_end, y_start, y_end])", node) if node.args.size != 1 && node.args.size != 6
          if node.args.size == 1
            op_e = emit_int32_const_reg(15, allocator, instructions)
            en_b = compile_node(node.args[0], allocator, instructions, fn)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            res_e = emit_native_call(NativeId::GLStateControl, [op_e, en_b, z_r], allocator, instructions, dest)
            [op_e, en_b, z_r].each { |r| allocator.free_temp(r) }
            return res_e
          end
          op_z = emit_int32_const_reg(18, allocator, instructions)
          zs_r = compile_gl_float32_arg(node.args[2], allocator, instructions, fn)
          ze_r = compile_gl_float32_arg(node.args[3], allocator, instructions, fn)
          tz_r = emit_native_call(NativeId::GLStateControl, [op_z, zs_r, ze_r], allocator, instructions)
          [op_z, zs_r, ze_r, tz_r].each { |r| allocator.free_temp(r) }

          op_y = emit_int32_const_reg(20, allocator, instructions)
          ys_r = compile_gl_float32_arg(node.args[4], allocator, instructions, fn)
          ye_r = compile_gl_float32_arg(node.args[5], allocator, instructions, fn)
          ty_r = emit_native_call(NativeId::GLStateControl, [op_y, ys_r, ye_r], allocator, instructions)
          [op_y, ys_r, ye_r, ty_r].each { |r| allocator.free_temp(r) }

          op_r = emit_int32_const_reg(12, allocator, instructions)
          a0_r = compile_node(node.args[0], allocator, instructions, fn)
          a1_r = compile_node(node.args[1], allocator, instructions, fn)
          res_r = emit_native_call(NativeId::GLStateControl, [op_r, a0_r, a1_r], allocator, instructions, dest)
          [op_r, a0_r, a1_r].each { |r| allocator.free_temp(r) }
          return res_r
        end
      end

      # 2D Wireframe Outline Rectangle: Citrine.draw_rectangle_lines(x, y, w, h, color)
      if node.name == "draw_rectangle_lines" && (obj_str.empty? || obj_str == "Citrine") && node.args.size == 5
        rx = compile_2d_int32_arg(node.args[0], allocator, instructions, fn)
        ry = compile_2d_int32_arg(node.args[1], allocator, instructions, fn)
        rw = compile_2d_int32_arg(node.args[2], allocator, instructions, fn)
        rh = compile_2d_int32_arg(node.args[3], allocator, instructions, fn)
        rc = compile_node(node.args[4], allocator, instructions, fn)
        rx2 = allocator.alloc_temp
        ry2 = allocator.alloc_temp
        instructions << Instruction.encode_abc(Opcode::Add, rx2, rx, rw)
        instructions << Instruction.encode_abc(Opcode::Add, ry2, ry, rh)
        seq = allocator.alloc_contiguous(5)
        [{rx, ry, rx2, ry}, {rx2, ry, rx2, ry2}, {rx2, ry2, rx, ry2}, {rx, ry2, rx, ry}].each do |(x1, y1, x2, y2)|
          instructions << Instruction.encode_abc(Opcode::Move, seq, x1, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, y1, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 2).to_u8, x2, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 3).to_u8, y2, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 4).to_u8, rc, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::DrawLine))
        end
        5.times { |k| allocator.free_temp((seq + k).to_u8) }
        [rx, ry, rw, rh, rc, rx2, ry2].each { |r| allocator.free_temp(r) }
        return dest
      end

      # Concurrency: spawn
      if (node.name == "spawn" || ((obj_str == "Citrine" || obj_str == "Fiber") && node.name == "spawn")) && node.block
        return compile_spawn(node, allocator, instructions, fn)
      end

      # PS2 Hardware Peripherals, File/Dir I/O, MemCard, HDD/USB FAT32, FireWire, and SMAP Net/Sockets
      # (Must run before `compile_concurrency_call` so `UDPSocket#receive` / `TCPSocket#send` are not treated as Channel ops)
      if periph_dest = compile_peripheral_call(node, allocator, instructions, fn, dest, obj_str)
        return periph_dest
      end

      # Concurrency calls (yield, Channel.new, send, receive, try_receive, size, capacity)
      if conc_dest = compile_concurrency_call(node, allocator, instructions, fn, dest, obj_str)
        return conc_dest
      end

      # Controller and Input Action calls
      if ctrl_dest = compile_controller_call(node, allocator, instructions, fn, dest, obj_str)
        return ctrl_dest
      end

      # Native API Calls (Citrine.draw_rectangle, GL.begin, etc.)
      is_gl_obj = obj_str == "Citrine::GL" || obj_str == "GL"
      is_audio_mod = obj_str == "Audio" || obj_str == "Citrine::Audio"
      is_draw2d_mod = obj_str == "Draw2D" || obj_str == "Citrine::Draw2D"
      cur_ns = @current_namespace
      cand_ns_def = cur_ns ? @program_defs["#{cur_ns}.#{node.name}"]? : nil
      is_empty_citrine_stub = (cur_ns == "Citrine") && (cand_ns_def.try { |d| d.body.is_a?(Crystal::Nop) } == true)
      ns_has_crystal_def = obj_str.empty? && @current_method_name != node.name && !cur_ns.nil? && !is_empty_citrine_stub && @function_indices.has_key?("#{cur_ns}.#{node.name}")
      audio_has_crystal_def = is_audio_mod && (@function_indices.has_key?("Citrine::Audio.#{node.name}") || @function_indices.has_key?("Audio.#{node.name}"))
      draw2d_has_crystal_def = is_draw2d_mod && (@function_indices.has_key?("Citrine::Draw2D.#{node.name}") || @function_indices.has_key?("Draw2D.#{node.name}"))
      has_named_args = !(node.named_args.nil? || node.named_args.not_nil!.empty?)
      is_pad_obj = !has_named_args && (
        obj_str == "Citrine" || (obj_str.empty? && !ns_has_crystal_def) || is_gl_obj ||
        obj_str.ends_with?("VirtualPad") || obj_str.ends_with?("VU0") ||
        (is_audio_mod && (!audio_has_crystal_def || node.name == "free_memory" || node.name == "get_free_memory")) ||
        obj_str == "Compute" || obj_str == "Citrine::Compute" ||
        obj_str == "Shader" || obj_str == "Citrine::Shader" ||
        (is_draw2d_mod && !draw2d_has_crystal_def) ||
        obj_str == "Draw3D" || obj_str == "Citrine::Draw3D"
      )
      if is_pad_obj
        if native_id = map_native_call(node.name, is_gl_obj)
          validate_native_call_arity(native_id, node.name, node.args.size, node)

          if (native_id == NativeId::ButtonPressed || native_id == NativeId::ButtonDown || native_id == NativeId::ButtonReleased)
            if node.args.size != 2
              compile_error("Citrine.#{node.name} requires explicit port and button: Citrine.#{node.name}(port, button), Citrine.player(port).#{node.name}(button), or Action.is_pressed?(action)", node)
            end
            check_port_literal(node.args[0], node.name, node)
          elsif native_id == NativeId::GetAnalog
            check_port_literal(node.args[0], "get_analog", node)
            if node.args[1].is_a?(Crystal::NumberLiteral)
              axis_val = node.args[1].as(Crystal::NumberLiteral).value.to_i?
              if axis_val.nil? || axis_val < 0 || axis_val > 3
                compile_error("Invalid analog axis #{node.args[1].as(Crystal::NumberLiteral).value}. Valid axes are 0 (LX), 1 (LY), 2 (RX), 3 (RY).", node)
              end
            end
          elsif native_id == NativeId::SetRumble
            check_port_literal(node.args[0], "set_rumble", node)
          end

          if @release_mode && (native_id == NativeId::Log || native_id == NativeId::DebugLog || native_id == NativeId::SetDebugOverlay)
            instructions << Instruction.encode_load_nil(dest)
            return dest
          end

          # Compile args into sequential registers (using Tier-1 Scratch fast-path for non-escaping DrawText/Log strings!)
          non_escaping_str_arg0 = (native_id == NativeId::DrawText || native_id == NativeId::DrawTextRotated ||
                                   native_id == NativeId::Log || native_id == NativeId::DebugLog)
          is_gl_float_call = (native_id == NativeId::GLVertex || native_id == NativeId::GLTexCoord ||
                              native_id == NativeId::GLTranslate || native_id == NativeId::GLRotate ||
                              native_id == NativeId::GLScale)
          arg_regs = [] of UInt8
          if native_id == NativeId::GLColor && node.args.size >= 3
            arg_regs << compile_gl_packed_color_args(node, allocator, instructions, fn)
          elsif is_gl_float_call
            node.args.each do |a|
              arg_regs << compile_gl_float32_arg(a, allocator, instructions, fn)
            end
            if (native_id == NativeId::GLVertex || native_id == NativeId::GLTranslate) && arg_regs.size == 2
              arg_regs << emit_int32_const_reg(0, allocator, instructions) # z = 0.0_f32
            elsif native_id == NativeId::GLScale && arg_regs.size == 2
              one_idx = add_constant(ConstValue.new(ConstType::Float32, float_val: 1.0_f32))
              one_r = allocator.alloc_temp
              instructions << Instruction.encode_ab_imm(Opcode::LoadConst, one_r, one_idx.to_u16)
              arg_regs << one_r # sz = 1.0_f32
            end
          else
            node.args.each_with_index do |a, idx|
              if idx == 0 && non_escaping_str_arg0
                arg_regs << compile_non_escaping_text_arg(a, allocator, instructions, fn)
              elsif idx == 0 && (native_id == NativeId::PlaySound || native_id == NativeId::StopSound || native_id == NativeId::AudioUnloadSound)
                arg_regs << compile_sound_handle_arg(a, allocator, instructions, fn)
              elsif idx == 0 && (native_id == NativeId::UnloadTexture || native_id == NativeId::TextureQuery || native_id == NativeId::GSDrawTexBatch3D)
                arg_regs << compile_texture_handle_arg(a, allocator, instructions, fn)
              elsif is_descriptor_ptr_arg?(native_id, idx)
                arg_regs << compile_descriptor_ptr_arg(a, allocator, instructions, fn)
              elsif is_2d_pixel_int_arg?(native_id, idx)
                arg_regs << compile_2d_int32_arg(a, allocator, instructions, fn)
              elsif (native_id == NativeId::DrawModel && idx == 2) || (native_id == NativeId::DrawModelEx && idx == 3)
                arg_regs << compile_gl_float32_arg(a, allocator, instructions, fn)
              else
                arg_regs << compile_node(a, allocator, instructions, fn)
              end
            end
          end
          if native_id == NativeId::DrawModel
            if arg_regs.size == 2
              one_idx = add_constant(ConstValue.new(ConstType::Float32, float_val: 1.0_f32))
              one_r = allocator.alloc_temp
              instructions << Instruction.encode_ab_imm(Opcode::LoadConst, one_r, one_idx.to_u16)
              arg_regs << one_r
            end
            if arg_regs.size == 3
              arg_regs << emit_int32_const_reg(-1, allocator, instructions) # 0xFFFFFFFF Color::WHITE
            end
          elsif native_id == NativeId::DrawModelEx && arg_regs.size == 5
            arg_regs << emit_int32_const_reg(-1, allocator, instructions) # 0xFFFFFFFF Color::WHITE
          elsif native_id == NativeId::DrawTexture && arg_regs.size == 3
            arg_regs << emit_int32_const_reg(-1, allocator, instructions) # 0xFFFFFFFF Color::White
          elsif native_id == NativeId::DrawTextureRec && arg_regs.size == 7
            arg_regs << emit_int32_const_reg(-1, allocator, instructions)
          elsif native_id == NativeId::DrawTexturePro && arg_regs.size < 14
            arg_regs << emit_int32_const_reg(0, allocator, instructions) if arg_regs.size == 11  # oy = 0.0f
            arg_regs << emit_int32_const_reg(-1, allocator, instructions) if arg_regs.size == 12 # tint = White
            arg_regs << emit_int32_const_reg(0, allocator, instructions) if arg_regs.size == 13  # flip_flags = 0
          end
          base_reg = if arg_regs.empty?
                       0_u8
                     elsif arg_regs.size == 1
                       arg_regs[0]
                     elsif (0...arg_regs.size - 1).all? { |i| arg_regs[i + 1] == arg_regs[i] + 1 }
                       arg_regs[0]
                     else
                       seq_base = allocator.alloc_contiguous(arg_regs.size)
                       arg_regs.each_with_index do |src, i|
                         dst = (seq_base + i).to_u8
                         instructions << Instruction.encode_abc(Opcode::Move, dst, src, 0_u8)
                       end
                       seq_base
                     end

          if native_id == NativeId::EndDrawing
            allocator.dead_temp_registers.each do |dead_r|
              next if dead_r == dest
              instructions << Instruction.encode_load_int(dead_r, 0_u16)
            end
          end

          # Instruction: OP_CALL_NATIVE dest, base_reg, argc | imm16: native_id
          instr_val = Instruction.call_native_raw(dest, base_reg, native_id)
          instructions << Instruction.new(instr_val)
          arg_regs.each { |r| allocator.free_temp(r) }
          if !arg_regs.empty? && base_reg != arg_regs[0]
            arg_regs.size.times do |i|
              allocator.free_temp((base_reg + i).to_u8)
            end
          end
          return dest
        end
      end

      # Vector2 constructors, static factories, & math helpers
      if (obj_str == "Vector2" || obj_str == "Citrine::Vector2") && (node.name == "new" || node.name == "zero" || node.name == "one")
        if node.name == "zero" || (node.name == "new" && node.args.empty?)
          z_r = emit_int32_const_reg(0, allocator, instructions)
          instructions << Instruction.encode_vec2_new(dest, z_r, z_r)
          allocator.free_temp(z_r)
          return dest
        elsif node.name == "one" && node.args.empty?
          one_idx = add_constant(ConstValue.new(ConstType::Float32, float_val: 1.0_f32))
          one_r = allocator.alloc_temp
          instructions << Instruction.encode_ab_imm(Opcode::LoadConst, one_r, one_idx.to_u16)
          instructions << Instruction.encode_vec2_new(dest, one_r, one_r)
          allocator.free_temp(one_r)
          return dest
        elsif node.name == "new" && node.args.size == 2
          x_reg = compile_gl_float32_arg(node.args[0], allocator, instructions, fn)
          y_reg = compile_gl_float32_arg(node.args[1], allocator, instructions, fn)
          instructions << Instruction.encode_vec2_new(dest, x_reg, y_reg)
          allocator.free_temp(x_reg)
          allocator.free_temp(y_reg)
          return dest
        end
      end

      if node.obj && recv_inferred == "Vector2" && !user_type_defines_method?(node.obj, node.name)
        if node.name == "dot" && node.args.size == 1
          l_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          r_r = compile_node(node.args[0], allocator, instructions, fn)
          instructions << Instruction.encode_rrr(Opcode::Vec2Math, Vec2MathSubOp::Dot.value, dest, l_r, r_r)
          allocator.free_temp(l_r)
          allocator.free_temp(r_r)
          return dest
        elsif node.name == "length" && node.args.empty?
          l_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          instructions << Instruction.encode_rrr(Opcode::Vec2Prop, Vec2PropSubOp::Len.value, dest, l_r, 0_u8)
          allocator.free_temp(l_r)
          return dest
        elsif node.name == "length_squared" && node.args.empty?
          l_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          instructions << Instruction.encode_rrr(Opcode::Vec2Prop, Vec2PropSubOp::LenSq.value, dest, l_r, 0_u8)
          allocator.free_temp(l_r)
          return dest
        end
      end

      # Color.hex(0xRRGGBB[, a]) / Color.from_hex(0xRRGGBB[, a]) / Color.fade(color, alpha_f32)
      if (obj_str == "Color" || obj_str == "Citrine::Color") && (node.name == "hex" || node.name == "from_hex") && (node.args.size == 1 || node.args.size == 2)
        if cv = eval_constant_ast(node)
          c_idx = add_constant(cv)
          instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, c_idx.to_u16)
          return dest
        end
        rgb_r = compile_node(node.args[0], allocator, instructions, fn)
        a_r = node.args.size == 2 ? compile_node(node.args[1], allocator, instructions, fn) : emit_int32_const_reg(255, allocator, instructions)
        m255 = emit_int32_const_reg(255, allocator, instructions)
        s8 = emit_int32_const_reg(8, allocator, instructions)
        s16 = emit_int32_const_reg(16, allocator, instructions)
        s24 = emit_int32_const_reg(24, allocator, instructions)
        rr = allocator.alloc_temp
        gg = allocator.alloc_temp
        bb = allocator.alloc_temp
        aa = allocator.alloc_temp
        instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Srl.value, rr, rgb_r, s16)
        instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, rr, rr, m255)
        instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Srl.value, gg, rgb_r, s8)
        instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, gg, gg, m255)
        instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, gg, gg, s8)
        instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, bb, rgb_r, m255)
        instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, bb, bb, s16)
        instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, aa, a_r, m255)
        instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, aa, aa, s24)
        instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, dest, rr, gg)
        instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, dest, dest, bb)
        instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, dest, dest, aa)
        [rgb_r, a_r, m255, s8, s16, s24, rr, gg, bb, aa].each { |r| allocator.free_temp(r) }
        return dest
      end

      if (obj_str == "Color" || obj_str == "Citrine::Color") && node.name == "fade" && node.args.size == 2
        fade_call = Crystal::Call.new(node.args[0], "fade", [node.args[1]])
        res_r = compile_node(fade_call, allocator, instructions, fn)
        instructions << Instruction.encode_abc(Opcode::Move, dest, res_r, 0_u8)
        allocator.free_temp(res_r)
        return dest
      end

      # Color constructors: Color.new(r, g, b, a = 255) or Color.new(packed_u32)
      if (obj_str == "Color" || obj_str == "Citrine::Color") && node.name == "new"
        if node.args.size == 1 && node.args[0].is_a?(Crystal::NumberLiteral)
          num_str = node.args[0].as(Crystal::NumberLiteral).value.gsub("_", "")
          val = if num_str.starts_with?("0x") || num_str.starts_with?("0X")
                  num_str[2..-1].to_u32?(16) || 0_u32
                else
                  num_str.to_u32? || 0_u32
                end
          c_idx = add_constant(ConstValue.new(ConstType::Color, uint_val: val))
          instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, c_idx.to_u16)
          return dest
        end

        all_literals = node.args.all? { |a| a.is_a?(Crystal::NumberLiteral) }
        if all_literals
          parse_u8 = ->(arg : Crystal::ASTNode?, default_val : UInt8) : UInt8 {
            if arg.is_a?(Crystal::NumberLiteral)
              clean = arg.value.gsub(/[^0-9]/, "")
              clean.to_u8? || default_val
            else
              default_val
            end
          }
          r = parse_u8.call(node.args[0]?, 0_u8)
          g = parse_u8.call(node.args[1]?, 0_u8)
          b = parse_u8.call(node.args[2]?, 0_u8)
          a = node.args.size >= 4 ? parse_u8.call(node.args[3]?, 255_u8) : 255_u8
          packed = ColorVal.new(r, g, b, a).to_u32
          c_idx = add_constant(ConstValue.new(ConstType::Color, uint_val: packed))
          instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, c_idx.to_u16)
          return dest
        else
          r_reg = node.args.size > 0 ? compile_node(node.args[0], allocator, instructions, fn) : begin
            t = allocator.alloc_temp
            instructions << Instruction.encode_load_int(t, 0_u16)
            t
          end
          g_reg = node.args.size > 1 ? compile_node(node.args[1], allocator, instructions, fn) : begin
            t = allocator.alloc_temp
            instructions << Instruction.encode_load_int(t, 0_u16)
            t
          end
          b_reg = node.args.size > 2 ? compile_node(node.args[2], allocator, instructions, fn) : begin
            t = allocator.alloc_temp
            instructions << Instruction.encode_load_int(t, 0_u16)
            t
          end
          a_reg = node.args.size > 3 ? compile_node(node.args[3], allocator, instructions, fn) : begin
            t = allocator.alloc_temp
            instructions << Instruction.encode_load_int(t, 255_u16)
            t
          end

          shift8 = allocator.alloc_temp
          instructions << Instruction.encode_load_int(shift8, 8_u16)
          g_sh = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, g_sh, g_reg, shift8)

          shift16 = allocator.alloc_temp
          instructions << Instruction.encode_load_int(shift16, 16_u16)
          b_sh = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, b_sh, b_reg, shift16)

          shift24 = allocator.alloc_temp
          instructions << Instruction.encode_load_int(shift24, 24_u16)
          a_sh = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, a_sh, a_reg, shift24)

          t1 = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, t1, r_reg, g_sh)
          t2 = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, t2, t1, b_sh)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, dest, t2, a_sh)

          allocator.free_temp(r_reg)
          allocator.free_temp(g_reg)
          allocator.free_temp(b_reg)
          allocator.free_temp(a_reg)
          allocator.free_temp(shift8)
          allocator.free_temp(g_sh)
          allocator.free_temp(shift16)
          allocator.free_temp(b_sh)
          allocator.free_temp(shift24)
          allocator.free_temp(a_sh)
          allocator.free_temp(t1)
          allocator.free_temp(t2)
          return dest
        end
      end

      # Color channel accessors on packed 32-bit 0xAABBGGRR values: .r, .g, .b, .a, .to_u32
      if node.obj && node.args.empty? && (recv_inferred == "Color" || recv_inferred == "Citrine::Color") &&
         ["r", "g", "b", "a", "to_u32"].includes?(node.name) && !user_type_defines_method?(node.obj, node.name)
        c_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        if node.name == "to_u32"
          instructions << Instruction.encode_abc(Opcode::Move, dest, c_reg, 0_u8)
          allocator.free_temp(c_reg)
          return dest
        end
        sh_bits = case node.name
                  when "g" then 8
                  when "b" then 16
                  when "a" then 24
                  else          0
                  end
        mask_r = emit_int32_const_reg(255, allocator, instructions)
        if sh_bits == 0
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, dest, c_reg, mask_r)
        else
          sh_r = emit_int32_const_reg(sh_bits, allocator, instructions)
          tmp_r = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Srl.value, tmp_r, c_reg, sh_r)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, dest, tmp_r, mask_r)
          allocator.free_temp(sh_r)
          allocator.free_temp(tmp_r)
        end
        allocator.free_temp(mask_r)
        allocator.free_temp(c_reg)
        return dest
      end

      if node.obj && node.args.size == 1 && (recv_inferred == "Color" || recv_inferred == "Citrine::Color") &&
         ["with_alpha", "alpha", "fade"].includes?(node.name) && !user_type_defines_method?(node.obj, node.name)
        c_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        rgb_mask_idx = add_constant(ConstValue.new(ConstType::Int32, int_val: 0x00FFFFFF, uint_val: 0x00FFFFFF_u32))
        rgb_mask_r = allocator.alloc_temp
        rgb_r = allocator.alloc_temp
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, rgb_mask_r, rgb_mask_idx.to_u16)
        instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, rgb_r, c_reg, rgb_mask_r)
        s24_r = emit_int32_const_reg(24, allocator, instructions)
        m255_r = emit_int32_const_reg(255, allocator, instructions)
        new_a_r = allocator.alloc_temp
        if node.name == "fade"
          factor_r = compile_gl_float32_arg(node.args[0], allocator, instructions, fn)
          cur_a_r = allocator.alloc_temp
          cur_af_r = allocator.alloc_temp
          scaled_r = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Srl.value, cur_a_r, c_reg, s24_r)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, cur_a_r, cur_a_r, m255_r)
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, cur_af_r, cur_a_r, 1_u8)
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fmul.value, scaled_r, cur_af_r, factor_r)
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, new_a_r, scaled_r, 0_u8)
          zero_r = emit_int32_const_reg(0, allocator, instructions)
          cmp_r = allocator.alloc_temp
          instructions << Instruction.encode_cmp(CompareSubOp::Lt, cmp_r, new_a_r, zero_r)
          j_lo = instructions.size
          instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
          instructions << Instruction.encode_abc(Opcode::Move, new_a_r, zero_r, 0_u8)
          instructions[j_lo] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - j_lo - 1).to_i16)
          instructions << Instruction.encode_cmp(CompareSubOp::Gt, cmp_r, new_a_r, m255_r)
          j_hi = instructions.size
          instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
          instructions << Instruction.encode_abc(Opcode::Move, new_a_r, m255_r, 0_u8)
          instructions[j_hi] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - j_hi - 1).to_i16)
          [factor_r, cur_a_r, cur_af_r, scaled_r, zero_r, cmp_r].each { |r| allocator.free_temp(r) }
        else
          raw_a = compile_2d_int32_arg(node.args[0], allocator, instructions, fn)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, new_a_r, raw_a, m255_r)
          allocator.free_temp(raw_a)
        end
        instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, new_a_r, new_a_r, s24_r)
        instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, dest, rgb_r, new_a_r)
        [c_reg, rgb_mask_r, rgb_r, s24_r, m255_r, new_a_r].each { |r| allocator.free_temp(r) }
        return dest
      end

      # C-ABI FFI Calls (`lib` fun imports, C structs/unions, Proc#pointer, FixedPoint & ADPCM intrinsics)
      # Must run before untyped `Vector2` `.x`/`.y` fallback so C `struct` fields named `x` or `y` resolve cleanly!
      if cabi_dest = compile_c_abi_call(node, allocator, instructions, fn, dest, obj_str)
        return cabi_dest
      end

      has_class_method = @instance_method_names.includes?(node.name)
      if (recv_inferred == "Vector2" || !has_class_method) && !is_c_record_type?(recv_inferred)
        if node.name == "x" && node.obj && node.args.empty?
          obj_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          instructions << Instruction.encode_vec2_get_x(dest, obj_reg)
          return dest
        elsif node.name == "y" && node.obj && node.args.empty?
          obj_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          instructions << Instruction.encode_vec2_get_y(dest, obj_reg)
          return dest
        elsif node.name == "x=" && node.obj && node.args.size > 0
          obj_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          val_reg = compile_gl_float32_arg(node.args[0], allocator, instructions, fn)
          instructions << Instruction.encode_vec2_set_x(obj_reg, val_reg)
          allocator.free_temp(val_reg)
          return obj_reg
        elsif node.name == "y=" && node.obj && node.args.size > 0
          obj_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          val_reg = compile_gl_float32_arg(node.args[0], allocator, instructions, fn)
          instructions << Instruction.encode_vec2_set_y(obj_reg, val_reg)
          allocator.free_temp(val_reg)
          return obj_reg
        end
      end

      # Memory Calls (IO::Memory, Pointer, Box, Context arenas, GC, Memory stats)
      if mem_dest = compile_memory_call(node, allocator, instructions, fn, dest, obj_str)
        return mem_dest
      end

      # Collection Calls (arrays, ranges, static arrays, map, select, each)
      if coll_dest = compile_collection_call(node, allocator, instructions, fn, dest, obj_str)
        return coll_dest
      end

      # String Calls (Regex, string helpers, Enums, to_s)
      if str_dest = compile_string_call(node, allocator, instructions, fn, dest, obj_str)
        return str_dest
      end

      # Object-Oriented Calls (Classes, super, instance methods, properties, free functions)
      compile_oop_call(node, allocator, instructions, fn, dest, obj_str)
    end

    # Converts an untyped `Number` (`Int32 | Float32`) 32-bit register to IEEE-754 `Float32`.
    # Finite non-zero normalized `Float32` values have biased exponent `((bits >> 23) & 0xFF)` in `1..254`,
    # whereas `Int32` values in `-8_388_608..8_388_607` have exponent bits `0` or `255` (and `0` == `0.0_f32`).
    private def emit_number_to_float32(
      dest : UInt8,
      src_reg : UInt8,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
    )
      sh_r = allocator.alloc_temp
      mask_r = allocator.alloc_temp
      exp_r = allocator.alloc_temp
      zero_r = allocator.alloc_temp
      max_r = allocator.alloc_temp
      gt_r = allocator.alloc_temp
      lt_r = allocator.alloc_temp
      flt_r = allocator.alloc_temp

      instructions << Instruction.encode_load_int(sh_r, 23_u16)
      instructions << Instruction.encode_load_int(mask_r, 255_u16)
      instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sra.value, exp_r, src_reg, sh_r)
      instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, exp_r, exp_r, mask_r)
      instructions << Instruction.encode_load_int(zero_r, 0_u16)
      instructions << Instruction.encode_load_int(max_r, 255_u16)
      instructions << Instruction.encode_cmp(CompareSubOp::Gt, gt_r, exp_r, zero_r)
      instructions << Instruction.encode_cmp(CompareSubOp::Lt, lt_r, exp_r, max_r)
      instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, flt_r, gt_r, lt_r)

      j_conv = instructions.size
      instructions << Instruction.encode_jump_if_false(flt_r, 0_i16)
      instructions << Instruction.encode_abc(Opcode::Move, dest, src_reg, 0_u8)
      j_done = instructions.size
      instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
      instructions[j_conv] = Instruction.encode_jump_if_false(flt_r, (instructions.size - j_conv - 1).to_i16)
      instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, dest, src_reg, 1_u8)
      instructions[j_done] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - j_done - 1).to_i16)

      [sh_r, mask_r, exp_r, zero_r, max_r, gt_r, lt_r, flt_r].each { |r| allocator.free_temp(r) }
    end

    private def emit_number_to_int32(
      dest : UInt8,
      src_reg : UInt8,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
    )
      sh_r = allocator.alloc_temp
      mask_r = allocator.alloc_temp
      exp_r = allocator.alloc_temp
      zero_r = allocator.alloc_temp
      max_r = allocator.alloc_temp
      gt_r = allocator.alloc_temp
      lt_r = allocator.alloc_temp
      flt_r = allocator.alloc_temp

      instructions << Instruction.encode_load_int(sh_r, 23_u16)
      instructions << Instruction.encode_load_int(mask_r, 255_u16)
      instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sra.value, exp_r, src_reg, sh_r)
      instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, exp_r, exp_r, mask_r)
      instructions << Instruction.encode_load_int(zero_r, 0_u16)
      instructions << Instruction.encode_load_int(max_r, 255_u16)
      instructions << Instruction.encode_cmp(CompareSubOp::Gt, gt_r, exp_r, zero_r)
      instructions << Instruction.encode_cmp(CompareSubOp::Lt, lt_r, exp_r, max_r)
      instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, flt_r, gt_r, lt_r)

      j_keep = instructions.size
      instructions << Instruction.encode_jump_if_false(flt_r, 0_i16)
      instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, dest, src_reg, 0_u8)
      j_done = instructions.size
      instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
      instructions[j_keep] = Instruction.encode_jump_if_false(flt_r, (instructions.size - j_keep - 1).to_i16)
      instructions << Instruction.encode_abc(Opcode::Move, dest, src_reg, 0_u8)
      instructions[j_done] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - j_done - 1).to_i16)

      [sh_r, mask_r, exp_r, zero_r, max_r, gt_r, lt_r, flt_r].each { |r| allocator.free_temp(r) }
    end

    private def emit_float32_floor(
      dest : UInt8,
      src_reg : UInt8,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
    )
      one_c = add_constant(ConstValue.new(ConstType::Float32, float_val: 1.0_f32))
      one_r = allocator.alloc_temp
      zero_r = allocator.alloc_temp
      int_r = allocator.alloc_temp
      diff_r = allocator.alloc_temp
      cmp_r = allocator.alloc_temp
      instructions << Instruction.encode_ab_imm(Opcode::LoadConst, one_r, one_c.to_u16)
      instructions << Instruction.encode_load_int(zero_r, 0_u16)
      instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, int_r, src_reg, 0_u8)
      instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, dest, int_r, 1_u8)
      instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsub.value, diff_r, src_reg, dest)
      instructions << Instruction.encode_cmp(CompareSubOp::Lt, cmp_r, diff_r, zero_r)
      j_ok = instructions.size
      instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
      instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fsub.value, dest, dest, one_r)
      instructions[j_ok] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - j_ok - 1).to_i16)
      [one_r, zero_r, int_r, diff_r, cmp_r].each { |r| allocator.free_temp(r) }
    end

    # Compiles a numeric GL coordinate/angle/scale argument into a guaranteed IEEE-754 Float32 register.
    private def compile_gl_float32_arg(
      arg : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      if (cv = eval_constant_ast(arg)) && (cv.type == ConstType::Float32 || cv.type == ConstType::Int32)
        fv = cv.type == ConstType::Float32 ? cv.float_val : cv.int_val.to_f32
        if fv == 0.0_f32 && !fv.sign_bit.==(1)
          return emit_int32_const_reg(0, allocator, instructions)
        end
        c_idx = add_constant(ConstValue.new(ConstType::Float32, float_val: fv))
        out_r = allocator.alloc_temp
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, out_r, c_idx.to_u16)
        return out_r
      end

      arg_t = infer_expr_type(arg)
      raw_r = compile_node(arg, allocator, instructions, fn)
      return raw_r if is_float_type?(arg_t)

      out_r = allocator.alloc_temp
      if is_ambiguous_number_type?(arg_t)
        emit_number_to_float32(out_r, raw_r, allocator, instructions)
      else
        instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, out_r, raw_r, 1_u8)
      end
      allocator.free_temp(raw_r)
      out_r
    end

    # Packs 3- or 4-argument GL.color(r, g, b[, a]) or GL.color3f/color4f(rf, gf, bf[, af]) into a 32-bit RGBA register.
    private def compile_gl_packed_color_args(
      node : Crystal::Call,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      is_unit_float = (node.name == "color3f" || node.name == "color4f")
      if !is_unit_float
        col_call = Crystal::Call.new(Crystal::Path.new(["Color"]), "new", node.args.map(&.clone))
        return compile_node(col_call, allocator, instructions, fn)
      end

      scale_idx = add_constant(ConstValue.new(ConstType::Float32, float_val: 255.0_f32))
      scale_r = allocator.alloc_temp
      instructions << Instruction.encode_ab_imm(Opcode::LoadConst, scale_r, scale_idx.to_u16)
      mask_ff = emit_int32_const_reg(255, allocator, instructions)

      chan_regs = Array(UInt8).new(4)
      4.times do |i|
        if i < node.args.size
          f_r = compile_gl_float32_arg(node.args[i], allocator, instructions, fn)
          scaled_r = allocator.alloc_temp
          int_r = allocator.alloc_temp
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::Fmul.value, scaled_r, f_r, scale_r)
          instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, int_r, scaled_r, 0_u8)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, int_r, int_r, mask_ff)
          allocator.free_temp(f_r)
          allocator.free_temp(scaled_r)
          chan_regs << int_r
        else
          chan_regs << emit_int32_const_reg(255, allocator, instructions)
        end
      end

      sh8 = emit_int32_const_reg(8, allocator, instructions)
      sh16 = emit_int32_const_reg(16, allocator, instructions)
      sh24 = emit_int32_const_reg(24, allocator, instructions)
      g_sh = allocator.alloc_temp
      b_sh = allocator.alloc_temp
      a_sh = allocator.alloc_temp
      out_r = allocator.alloc_temp

      instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, g_sh, chan_regs[1], sh8)
      instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, b_sh, chan_regs[2], sh16)
      instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, a_sh, chan_regs[3], sh24)
      instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, out_r, chan_regs[0], g_sh)
      instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, out_r, out_r, b_sh)
      instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, out_r, out_r, a_sh)

      [scale_r, mask_ff, sh8, sh16, sh24, g_sh, b_sh, a_sh].each { |r| allocator.free_temp(r) }
      chan_regs.each { |r| allocator.free_temp(r) }
      out_r
    end

    private def is_sound_struct_type?(t : String?) : Bool
      return false unless t
      clean = strip_nilable_type(t)
      clean == "Sound" || clean == "Citrine::Sound" || clean == "Audio::Sound" || clean == "Citrine::Audio::Sound"
    end

    private def is_texture_struct_type?(t : String?) : Bool
      return false unless t
      clean = strip_nilable_type(t)
      clean == "Texture" || clean == "Citrine::Texture"
    end

    private def compile_sound_handle_arg(
      arg : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      if is_sound_struct_type?(infer_expr_type(arg))
        compile_node(Crystal::Call.new(arg, "handle"), allocator, instructions, fn)
      else
        compile_node(arg, allocator, instructions, fn)
      end
    end

    private def compile_texture_handle_arg(
      arg : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      if is_texture_struct_type?(infer_expr_type(arg))
        compile_node(Crystal::Call.new(arg, "handle"), allocator, instructions, fn)
      else
        compile_node(arg, allocator, instructions, fn)
      end
    end

    private def is_descriptor_ptr_arg?(native_id : NativeId, idx : Int32) : Bool
      case native_id
      when NativeId::GSDrawBatch3D, NativeId::VU0ParticleStep3D, NativeId::GSFlushParticles3D,
           NativeId::VU0VerletIntegrate, NativeId::VU0Verlet3DIntegrate, NativeId::RaytraceScene
        idx == 0
      when NativeId::GSDrawTexBatch3D
        idx == 1
      when NativeId::SpatialGridStep, NativeId::Verlet3DSolveConstraints, NativeId::ShadeMeshLights
        idx == 0 || idx == 1
      else
        false
      end
    end

    private def compile_descriptor_ptr_arg(
      arg : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      arg_t = strip_nilable_type(infer_expr_type(arg))
      if arg_t && !arg_t.starts_with?("Pointer") && arg_t != "Int32" && arg_t != "UInt32"
        if (cls = resolve_class_info(arg_t)) && cls.methods.has_key?("to_unsafe")
          return compile_node(Crystal::Call.new(arg, "to_unsafe"), allocator, instructions, fn)
        end
      end
      compile_node(arg, allocator, instructions, fn)
    end

    private def is_2d_pixel_int_arg?(native_id : NativeId, idx : Int32) : Bool
      case native_id
      when NativeId::DrawRectangle then idx >= 0 && idx <= 3
      when NativeId::DrawCircle    then idx >= 0 && idx <= 2
      when NativeId::DrawLine      then idx >= 0 && idx <= 3
      when NativeId::DrawTriangle  then idx >= 0 && idx <= 5
      when NativeId::DrawQuad      then idx >= 0 && idx <= 7
      when NativeId::DrawText      then idx >= 1 && idx <= 3
      when NativeId::DrawTexture   then idx == 1 || idx == 2
      else                              false
      end
    end

    private def compile_2d_int32_arg(
      arg : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      if arg.is_a?(Crystal::NumberLiteral)
        clean = arg.value.gsub("_", "")
        if clean.includes?(".") || arg.kind.f32? || arg.kind.f64?
          iv = clean.to_f32.to_i32
          return emit_int32_const_reg(iv, allocator, instructions)
        end
      end
      arg_t = infer_expr_type(arg)
      raw_r = compile_node(arg, allocator, instructions, fn)
      if is_float_type?(arg_t)
        out_r = allocator.alloc_temp
        instructions << Instruction.encode_rrr(Opcode::FloatAlu, FloatAluSubOp::FcvtSW.value, out_r, raw_r, 0_u8)
        allocator.free_temp(raw_r)
        out_r
      elsif is_ambiguous_number_type?(arg_t)
        out_r = allocator.alloc_temp
        emit_number_to_int32(out_r, raw_r, allocator, instructions)
        allocator.free_temp(raw_r)
        out_r
      else
        raw_r
      end
    end
  end
end
