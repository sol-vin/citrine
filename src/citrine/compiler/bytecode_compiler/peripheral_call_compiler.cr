require "compiler/crystal/syntax"
require "./types"
require "../opcode"
require "../register_alloc"

module Citrine
  class BytecodeCompiler
    private def emit_string_const_reg(
      text : String,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
    ) : UInt8
      s_idx = add_string(text)
      c_idx = add_constant(ConstValue.new(ConstType::String, int_val: s_idx, str_val: text))
      reg = allocator.alloc_temp
      instructions << Instruction.encode_ab_imm(Opcode::LoadConst, reg, c_idx.to_u16)
      reg
    end

    private def emit_int32_const_reg(
      val : Int32,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
    ) : UInt8
      reg = allocator.alloc_temp
      if val >= -32768 && val <= 32767
        instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Int16.value, reg, (val & 0xFFFF).to_u16)
      else
        c_idx = add_constant(ConstValue.new(ConstType::Int32, int_val: val, uint_val: val.to_u32!))
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, reg, c_idx.to_u16)
      end
      reg
    end

    private def emit_string_concat_regs(
      left_reg : UInt8,
      right_reg : UInt8,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
    ) : UInt8
      out_reg = allocator.alloc_temp
      seq = allocator.alloc_contiguous(2)
      instructions << Instruction.encode_abc(Opcode::Move, seq, left_reg, 0_u8)
      instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, right_reg, 0_u8)
      instructions << Instruction.new(Instruction.call_native_raw(out_reg, seq, NativeId::StringConcat))
      allocator.free_temp(seq)
      allocator.free_temp((seq + 1).to_u8)
      out_reg
    end

    # Unwraps a `Bytes` / `Slice(T)` header into `{raw_ptr_reg, byte_len_reg}` or returns `{ptr_reg, -1}` for `String`.
    private def compile_raw_buffer_ptr_and_len(
      arg_node : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : Tuple(UInt8, UInt8)
      arg_t = infer_expr_type(arg_node)
      val_reg = compile_node(arg_node, allocator, instructions, fn)

      if arg_t == "Bytes" || arg_t.try(&.starts_with?("Slice")) == true
        ptr_reg = allocator.alloc_temp
        cnt_reg = allocator.alloc_temp
        stride_reg = allocator.alloc_temp
        len_reg = allocator.alloc_temp
        seq = allocator.alloc_contiguous(2)

        instructions << Instruction.encode_abc(Opcode::Move, seq, val_reg, 0_u8)
        instructions << Instruction.encode_load_int((seq + 1).to_u8, 0_u16)
        instructions << Instruction.new(Instruction.call_native_raw(ptr_reg, seq, NativeId::ObjectGetField))

        instructions << Instruction.encode_abc(Opcode::Move, seq, val_reg, 0_u8)
        instructions << Instruction.encode_load_int((seq + 1).to_u8, 1_u16)
        instructions << Instruction.new(Instruction.call_native_raw(cnt_reg, seq, NativeId::ObjectGetField))

        instructions << Instruction.encode_abc(Opcode::Move, seq, val_reg, 0_u8)
        instructions << Instruction.encode_load_int((seq + 1).to_u8, 2_u16)
        instructions << Instruction.new(Instruction.call_native_raw(stride_reg, seq, NativeId::ObjectGetField))

        instructions << Instruction.encode_rrr(Opcode::Mul, MulSubOp::MulLo.value, len_reg, cnt_reg, stride_reg)

        allocator.free_temp(seq)
        allocator.free_temp((seq + 1).to_u8)
        allocator.free_temp(cnt_reg)
        allocator.free_temp(stride_reg)
        allocator.free_temp(val_reg)
        {ptr_reg, len_reg}
      elsif arg_t.try(&.includes?("Memory")) == true
        str_reg = allocator.alloc_temp
        instructions << Instruction.new(Instruction.call_native_raw(str_reg, val_reg, NativeId::MemoryIOToS))
        allocator.free_temp(val_reg)
        len_reg = emit_int32_const_reg(-1, allocator, instructions)
        {str_reg, len_reg}
      elsif arg_t.try(&.starts_with?("Pointer")) == true
        len_reg = emit_int32_const_reg(0x7FFF_FFFF, allocator, instructions)
        {val_reg, len_reg}
      else
        len_reg = emit_int32_const_reg(-1, allocator, instructions)
        {val_reg, len_reg}
      end
    end

    # Unwraps either a `Bytes`/`Slice(UInt8)` (field 0) or a `Pointer(T)` into a raw address register.
    private def compile_sector_buffer_ptr(
      arg_node : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      arg_t = infer_expr_type(arg_node)
      val_reg = compile_node(arg_node, allocator, instructions, fn)
      if arg_t == "Bytes" || arg_t.try(&.starts_with?("Slice")) == true
        ptr_reg = allocator.alloc_temp
        seq = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq, val_reg, 0_u8)
        instructions << Instruction.encode_load_int((seq + 1).to_u8, 0_u16)
        instructions << Instruction.new(Instruction.call_native_raw(ptr_reg, seq, NativeId::ObjectGetField))
        allocator.free_temp(seq)
        allocator.free_temp((seq + 1).to_u8)
        allocator.free_temp(val_reg)
        ptr_reg
      else
        val_reg
      end
    end

    # Translates ASCII / Citrine::Input::Keyboard key constants to USB HID Usage Page 0x07 scancodes,
    # while preserving raw HID Usage IDs (0x04..0x1F and modifier scancodes 0xE0..0xE7).
    private def map_static_usb_key_code(code : Int32) : Int32
      case code
      when 65..90  then (code - 65) + 0x04 # KEY_A..KEY_Z -> 0x04..0x1D
      when 97..122 then (code - 97) + 0x04 # 'a'..'z' -> 0x04..0x1D
      when 49..57  then (code - 49) + 0x1E # KEY_ONE..KEY_NINE -> 0x1E..0x26
      when 48      then 0x27               # KEY_ZERO -> 0x27
      when 257     then 0x28               # KEY_ENTER
      when 256     then 0x29               # KEY_ESCAPE
      when 259     then 0x2A               # KEY_BACKSPACE
      when 258     then 0x2B               # KEY_TAB
      when 32      then 0x2C               # KEY_SPACE
      when 45      then 0x2D               # KEY_MINUS
      when 39      then 0x34               # KEY_APOSTROPHE
      when 44      then 0x36               # KEY_COMMA
      when 46      then 0x37               # KEY_PERIOD
      when 47      then 0x38               # KEY_SLASH
      when 262     then 0x4F               # KEY_RIGHT
      when 263     then 0x50               # KEY_LEFT
      when 264     then 0x51               # KEY_DOWN
      when 265     then 0x52               # KEY_UP
      else              code
      end
    end

    private def compile_usb_hid_key_reg(
      arg_node : Crystal::ASTNode,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      # Resolve compile-time numeric literals & Keyboard::KEY_* constants directly
      static_val : Int32? = nil
      if arg_node.is_a?(Crystal::NumberLiteral)
        static_val = arg_node.value.gsub("_", "").to_i?
      elsif arg_node.is_a?(Crystal::CharLiteral)
        static_val = arg_node.value.ord
      elsif arg_node.is_a?(Crystal::Path)
        full = arg_node.names.join("::")
        last = arg_node.names.last
        if cnode = (@program_constants[full]? || @program_constants["Citrine::Input::Keyboard::#{last}"]? || @program_constants["Keyboard::#{last}"]? || @program_constants[last]?)
          if cnode.is_a?(Crystal::NumberLiteral)
            static_val = cnode.value.gsub("_", "").to_i?
          end
        end
        if static_val.nil?
          static_val = case last
                       when "KEY_SPACE"      then 32
                       when "KEY_APOSTROPHE" then 39
                       when "KEY_COMMA"      then 44
                       when "KEY_MINUS"      then 45
                       when "KEY_PERIOD"     then 46
                       when "KEY_SLASH"      then 47
                       when "KEY_ZERO"       then 48
                       when "KEY_ONE"        then 49
                       when "KEY_TWO"        then 50
                       when "KEY_THREE"      then 51
                       when "KEY_FOUR"       then 52
                       when "KEY_FIVE"       then 53
                       when "KEY_SIX"        then 54
                       when "KEY_SEVEN"      then 55
                       when "KEY_EIGHT"      then 56
                       when "KEY_NINE"       then 57
                       when "KEY_ESCAPE"     then 256
                       when "KEY_ENTER"      then 257
                       when "KEY_TAB"        then 258
                       when "KEY_BACKSPACE"  then 259
                       when "KEY_RIGHT"      then 262
                       when "KEY_LEFT"       then 263
                       when "KEY_DOWN"       then 264
                       when "KEY_UP"         then 265
                       when /\AKEY_([A-Z])\z/
                         $1[0].ord
                       else
                         nil
                       end
        end
      end

      if sv = static_val
        return emit_int32_const_reg(map_static_usb_key_code(sv), allocator, instructions)
      end

      # Dynamic runtime key variable: convert ASCII 'A'..'Z' (65..90) -> 0x04..0x1D if in range
      raw_reg = compile_node(arg_node, allocator, instructions, fn)
      out_reg = allocator.alloc_temp
      instructions << Instruction.encode_abc(Opcode::Move, out_reg, raw_reg, 0_u8)
      allocator.free_temp(raw_reg)

      c65 = emit_int32_const_reg(65, allocator, instructions)
      c90 = emit_int32_const_reg(90, allocator, instructions)
      ge_r = allocator.alloc_temp
      le_r = allocator.alloc_temp
      both_r = allocator.alloc_temp
      instructions << Instruction.encode_cmp(CompareSubOp::Ge, ge_r, out_reg, c65)
      instructions << Instruction.encode_cmp(CompareSubOp::Le, le_r, out_reg, c90)
      instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, both_r, ge_r, le_r)
      skip_j = instructions.size
      instructions << Instruction.encode_jump_if_false(both_r, 0_i16)
      c61 = emit_int32_const_reg(61, allocator, instructions) # 65 - 4 = 61
      instructions << Instruction.encode_rrr(Opcode::Sub, SubSubOp::SubI32.value, out_reg, out_reg, c61)
      allocator.free_temp(c61)
      instructions[skip_j] = Instruction.encode_jump_if_false(both_r, (instructions.size - skip_j - 1).to_i16)
      [c65, c90, ge_r, le_r, both_r].each { |r| allocator.free_temp(r) }
      out_reg
    end

    private def build_mc_path_reg(
      port_reg : UInt8,
      dir_reg : UInt8?,
      file_reg : UInt8?,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
    ) : UInt8
      prefix_reg = allocator.alloc_temp
      zero_r = emit_int32_const_reg(0, allocator, instructions)
      is_p0 = allocator.alloc_temp
      instructions << Instruction.encode_cmp(CompareSubOp::Eq, is_p0, port_reg, zero_r)
      j_p1 = instructions.size
      instructions << Instruction.encode_jump_if_false(is_p0, 0_i16)
      mc0_r = emit_string_const_reg("mc0:/", allocator, instructions)
      instructions << Instruction.encode_abc(Opcode::Move, prefix_reg, mc0_r, 0_u8)
      allocator.free_temp(mc0_r)
      j_done = instructions.size
      instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
      instructions[j_p1] = Instruction.encode_jump_if_false(is_p0, (instructions.size - j_p1 - 1).to_i16)
      mc1_r = emit_string_const_reg("mc1:/", allocator, instructions)
      instructions << Instruction.encode_abc(Opcode::Move, prefix_reg, mc1_r, 0_u8)
      allocator.free_temp(mc1_r)
      instructions[j_done] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - j_done - 1).to_i16)
      allocator.free_temp(zero_r)
      allocator.free_temp(is_p0)

      cur_reg = prefix_reg
      if dr = dir_reg
        nxt = emit_string_concat_regs(cur_reg, dr, allocator, instructions)
        allocator.free_temp(cur_reg)
        cur_reg = nxt
      end
      if fr = file_reg
        slash_r = emit_string_const_reg("/", allocator, instructions)
        with_slash = emit_string_concat_regs(cur_reg, slash_r, allocator, instructions)
        allocator.free_temp(slash_r)
        allocator.free_temp(cur_reg)
        with_file = emit_string_concat_regs(with_slash, fr, allocator, instructions)
        allocator.free_temp(with_slash)
        cur_reg = with_file
      end
      cur_reg
    end

    private def compile_peripheral_probe_flag(
      mask : Int32,
      dest : UInt8,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
    ) : UInt8
      zero_r = emit_int32_const_reg(0, allocator, instructions)
      flags_r = allocator.alloc_temp
      instructions << Instruction.new(Instruction.call_native_raw(flags_r, zero_r, NativeId::PeripheralProbe))
      mask_r = emit_int32_const_reg(mask, allocator, instructions)
      masked_r = allocator.alloc_temp
      instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, masked_r, flags_r, mask_r)
      instructions << Instruction.encode_cmp(CompareSubOp::Ne, dest, masked_r, zero_r)
      [zero_r, flags_r, mask_r, masked_r].each { |r| allocator.free_temp(r) }
      dest
    end

    private def compile_peripheral_call(
      node : Crystal::Call,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
      dest : UInt8,
      obj_str : String,
    ) : UInt8?
      clean_obj = receiver_type_path_str(node.obj)
      recv_type = node.obj ? infer_expr_type(node.obj) : nil

      # =======================================================================
      # 1. File API (`File` / `Citrine::File`) — cdrom0:, host:, mc0:, mc1:, hdd0:, mass:
      # =======================================================================
      if clean_obj == "File" || clean_obj == "Citrine::File"
        case node.name
        when "read?"
          if node.args.size == 1
            p_reg = compile_node(node.args[0], allocator, instructions, fn)
            instructions << Instruction.new(Instruction.call_native_raw(dest, p_reg, NativeId::FsReadFile))
            allocator.free_temp(p_reg)
            return dest
          end
        when "read"
          if node.args.size == 1
            p_reg = compile_node(node.args[0], allocator, instructions, fn)
            instructions << Instruction.new(Instruction.call_native_raw(dest, p_reg, NativeId::FsReadFile))
            allocator.free_temp(p_reg)

            ok_j = instructions.size
            instructions << Instruction.encode_jump_if_true(dest, 0_i16)
            msg_lit = Crystal::StringLiteral.new("File not found")
            exc_reg = if @classes.has_key?("Exception")
                        compile_node(Crystal::Call.new(Crystal::Path.new(["Exception"]), "new", [msg_lit] of Crystal::ASTNode), allocator, instructions, fn)
                      else
                        emit_string_const_reg("File not found", allocator, instructions)
                      end
            dummy = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(dummy, exc_reg, NativeId::ExcRaise))
            allocator.free_temp(dummy)
            allocator.free_temp(exc_reg)
            instructions[ok_j] = Instruction.encode_jump_if_true(dest, (instructions.size - ok_j - 1).to_i16)
            return dest
          end
        when "read_lines"
          if node.args.size == 1
            read_call = Crystal::Call.new(Crystal::Path.new(["File"]), "read", [node.args[0]])
            raw_reg = compile_node(read_call, allocator, instructions, fn)
            crlf_r = emit_string_const_reg("\r\n", allocator, instructions)
            lf_r = emit_string_const_reg("\n", allocator, instructions)
            norm_reg = allocator.alloc_temp
            seq3 = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq3, raw_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq3 + 1).to_u8, crlf_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq3 + 2).to_u8, lf_r, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(norm_reg, seq3, NativeId::StringReplace))
            3.times { |i| allocator.free_temp((seq3 + i).to_u8) }
            allocator.free_temp(raw_reg)
            allocator.free_temp(crlf_r)

            chomped_reg = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(chomped_reg, norm_reg, NativeId::StringChomp))
            allocator.free_temp(norm_reg)

            sz_reg = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(sz_reg, chomped_reg, NativeId::StringSize))
            zero_r = emit_int32_const_reg(0, allocator, instructions)
            is_empty = allocator.alloc_temp
            instructions << Instruction.encode_cmp(CompareSubOp::Eq, is_empty, sz_reg, zero_r)
            j_nonempty = instructions.size
            instructions << Instruction.encode_jump_if_false(is_empty, 0_i16)
            cap_r = emit_int32_const_reg(4, allocator, instructions)
            instructions << Instruction.new(Instruction.call_native_raw(dest, cap_r, NativeId::ArrayNew))
            allocator.free_temp(cap_r)
            j_done = instructions.size
            instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)

            instructions[j_nonempty] = Instruction.encode_jump_if_false(is_empty, (instructions.size - j_nonempty - 1).to_i16)
            seq2 = allocator.alloc_contiguous(2)
            instructions << Instruction.encode_abc(Opcode::Move, seq2, chomped_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq2 + 1).to_u8, lf_r, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq2, NativeId::StringSplit))
            allocator.free_temp(seq2)
            allocator.free_temp((seq2 + 1).to_u8)
            instructions[j_done] = Instruction.encode_branch(Opcode::Jump, 0_u8, (instructions.size - j_done - 1).to_i16)

            [lf_r, chomped_reg, sz_reg, zero_r, is_empty].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "write"
          if node.args.size == 2
            p_reg = compile_node(node.args[0], allocator, instructions, fn)
            buf_reg, len_reg = compile_raw_buffer_ptr_and_len(node.args[1], allocator, instructions, fn)
            seq = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq, p_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, buf_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 2).to_u8, len_reg, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::FsWriteFile))
            3.times { |i| allocator.free_temp((seq + i).to_u8) }
            [p_reg, buf_reg, len_reg].each { |r| allocator.free_temp(r) }
            return dest
          elsif node.args.size == 3
            p_reg = compile_node(node.args[0], allocator, instructions, fn)
            buf_reg = compile_sector_buffer_ptr(node.args[1], allocator, instructions, fn)
            len_reg = compile_node(node.args[2], allocator, instructions, fn)
            seq = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq, p_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, buf_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 2).to_u8, len_reg, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::FsWriteFile))
            3.times { |i| allocator.free_temp((seq + i).to_u8) }
            [p_reg, buf_reg, len_reg].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "exists?"
          if node.args.size == 1
            p_reg = compile_node(node.args[0], allocator, instructions, fn)
            instructions << Instruction.new(Instruction.call_native_raw(dest, p_reg, NativeId::FsExists))
            allocator.free_temp(p_reg)
            return dest
          end
        when "size"
          if node.args.size == 1
            p_reg = compile_node(node.args[0], allocator, instructions, fn)
            instructions << Instruction.new(Instruction.call_native_raw(dest, p_reg, NativeId::FsSize))
            allocator.free_temp(p_reg)
            return dest
          end
        when "file?"
          if node.args.size == 1
            p_reg = compile_node(node.args[0], allocator, instructions, fn)
            sz_r = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(sz_r, p_reg, NativeId::FsSize))
            miss_r = emit_int32_const_reg(-1, allocator, instructions)
            dir_r = emit_int32_const_reg(-2, allocator, instructions)
            ne_miss = allocator.alloc_temp
            ne_dir = allocator.alloc_temp
            instructions << Instruction.encode_cmp(CompareSubOp::Ne, ne_miss, sz_r, miss_r)
            instructions << Instruction.encode_cmp(CompareSubOp::Ne, ne_dir, sz_r, dir_r)
            instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, dest, ne_miss, ne_dir)
            [p_reg, sz_r, miss_r, dir_r, ne_miss, ne_dir].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "directory?"
          if node.args.size == 1
            p_reg = compile_node(node.args[0], allocator, instructions, fn)
            sz_r = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(sz_r, p_reg, NativeId::FsSize))
            dir_code = emit_int32_const_reg(-2, allocator, instructions)
            instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, sz_r, dir_code)
            [p_reg, sz_r, dir_code].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "delete", "delete?"
          if node.args.size == 1
            p_reg = compile_node(node.args[0], allocator, instructions, fn)
            instructions << Instruction.new(Instruction.call_native_raw(dest, p_reg, NativeId::FsDelete))
            allocator.free_temp(p_reg)
            return dest
          end
        when "read_bytes"
          if node.args.size == 1
            p_reg = compile_node(node.args[0], allocator, instructions, fn)
            sz_reg = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(sz_reg, p_reg, NativeId::FsSize))
            zero_r = emit_int32_const_reg(0, allocator, instructions)
            ok_r = allocator.alloc_temp
            instructions << Instruction.encode_cmp(CompareSubOp::Ge, ok_r, sz_reg, zero_r)
            ok_j = instructions.size
            instructions << Instruction.encode_jump_if_true(ok_r, 0_i16)
            msg_lit = Crystal::StringLiteral.new("File not found")
            exc_reg = if @classes.has_key?("Exception")
                        compile_node(Crystal::Call.new(Crystal::Path.new(["Exception"]), "new", [msg_lit] of Crystal::ASTNode), allocator, instructions, fn)
                      else
                        emit_string_const_reg("File not found", allocator, instructions)
                      end
            dummy_e = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(dummy_e, exc_reg, NativeId::ExcRaise))
            allocator.free_temp(dummy_e)
            allocator.free_temp(exc_reg)
            instructions[ok_j] = Instruction.encode_jump_if_true(ok_r, (instructions.size - ok_j - 1).to_i16)
            allocator.free_temp(ok_r)

            alloc_sz = allocator.alloc_temp
            one_r = emit_int32_const_reg(1, allocator, instructions)
            is_pos = allocator.alloc_temp
            instructions << Instruction.encode_cmp(CompareSubOp::Gt, is_pos, sz_reg, zero_r)
            instructions << Instruction.encode_abc(Opcode::Move, alloc_sz, one_r, 0_u8)
            j_pos = instructions.size
            instructions << Instruction.encode_jump_if_false(is_pos, 0_i16)
            instructions << Instruction.encode_abc(Opcode::Move, alloc_sz, sz_reg, 0_u8)
            instructions[j_pos] = Instruction.encode_jump_if_false(is_pos, (instructions.size - j_pos - 1).to_i16)

            ptr_reg = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(ptr_reg, alloc_sz, NativeId::PointerMallocAtomic))
            allocator.free_temp(alloc_sz)

            j_skip_rd = instructions.size
            instructions << Instruction.encode_jump_if_false(is_pos, 0_i16)
            seq_rd = allocator.alloc_contiguous(4)
            instructions << Instruction.encode_abc(Opcode::Move, seq_rd, p_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_rd + 1).to_u8, zero_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_rd + 2).to_u8, ptr_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_rd + 3).to_u8, sz_reg, 0_u8)
            rd_got = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(rd_got, seq_rd, NativeId::FsReadChunk))
            allocator.free_temp(rd_got)
            4.times { |i| allocator.free_temp((seq_rd + i).to_u8) }
            instructions[j_skip_rd] = Instruction.encode_jump_if_false(is_pos, (instructions.size - j_skip_rd - 1).to_i16)

            seq_new = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_load_int(seq_new, TypeKind::Slice.value)
            instructions << Instruction.encode_load_int((seq_new + 1).to_u8, 4_u16)
            instructions << Instruction.encode_load_int((seq_new + 2).to_u8, 0_u16)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq_new, NativeId::ObjectNew))
            3.times { |i| allocator.free_temp((seq_new + i).to_u8) }

            [{0_u16, ptr_reg}, {1_u16, sz_reg}, {2_u16, one_r}, {3_u16, ptr_reg}].each do |(f_idx, f_reg)|
              seq_s = allocator.alloc_contiguous(3)
              instructions << Instruction.encode_abc(Opcode::Move, seq_s, dest, 0_u8)
              instructions << Instruction.encode_load_int((seq_s + 1).to_u8, f_idx)
              instructions << Instruction.encode_abc(Opcode::Move, (seq_s + 2).to_u8, f_reg, 0_u8)
              dummy = allocator.alloc_temp
              instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_s, NativeId::ObjectSetField))
              allocator.free_temp(dummy)
              3.times { |i| allocator.free_temp((seq_s + i).to_u8) }
            end
            [p_reg, sz_reg, zero_r, one_r, is_pos, ptr_reg].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "read_at"
          if node.args.size == 3 || node.args.size == 4
            p_reg = compile_node(node.args[0], allocator, instructions, fn)
            off_reg = compile_node(node.args[1], allocator, instructions, fn)
            buf_reg, cnt_reg = if node.args.size == 4
                                 {compile_sector_buffer_ptr(node.args[2], allocator, instructions, fn), compile_node(node.args[3], allocator, instructions, fn)}
                               else
                                 compile_raw_buffer_ptr_and_len(node.args[2], allocator, instructions, fn)
                               end
            seq = allocator.alloc_contiguous(4)
            instructions << Instruction.encode_abc(Opcode::Move, seq, p_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, off_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 2).to_u8, buf_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 3).to_u8, cnt_reg, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::FsReadChunk))
            4.times { |i| allocator.free_temp((seq + i).to_u8) }
            [p_reg, off_reg, buf_reg, cnt_reg].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "open"
          if node.args.size >= 1
            if (prog = @program) && !@classes.has_key?("FileStream")
              prog.structs["FileStream"] ||= StdlibPrelude.file_stream_def
              ensure_class_extracted("FileStream", prog)
            end
            new_args = node.args.size >= 2 ? [node.args[0], node.args[1]] : [node.args[0]]
            fs_call = Crystal::Call.new(Crystal::Path.new(["FileStream"]), "new", new_args)
            stream_reg = compile_node(fs_call, allocator, instructions, fn)
            if blk = node.block
              old_local_reg : UInt8? = nil
              old_var_type : String? = nil
              b_arg_name : String? = nil
              if ba = blk.args.first?
                b_arg_name = ba.name
                old_local_reg = allocator.local_map[ba.name]?
                old_var_type = @var_types[ba.name]?
                allocator.local_map[ba.name] = stream_reg
                @var_types[ba.name] = "FileStream"
              end
              body_res = compile_block_body(blk.body, allocator, instructions, fn)
              instructions << Instruction.encode_abc(Opcode::Move, dest, body_res, 0_u8)
              allocator.free_temp(body_res)

              # Mark @closed = true (field 3 of FileStream) on block exit
              if fs_cls = @classes["FileStream"]?
                if closed_idx = fs_cls.fields["closed"]?
                  seq_c = allocator.alloc_contiguous(3)
                  instructions << Instruction.encode_abc(Opcode::Move, seq_c, stream_reg, 0_u8)
                  instructions << Instruction.encode_load_int((seq_c + 1).to_u8, closed_idx.to_u16)
                  instructions << Instruction.encode_load_bool((seq_c + 2).to_u8, true)
                  dummy_c = allocator.alloc_temp
                  instructions << Instruction.new(Instruction.call_native_raw(dummy_c, seq_c, NativeId::ObjectSetField))
                  allocator.free_temp(dummy_c)
                  3.times { |i| allocator.free_temp((seq_c + i).to_u8) }
                end
              end

              if b_name = b_arg_name
                if orig_r = old_local_reg
                  allocator.local_map[b_name] = orig_r
                else
                  allocator.local_map.delete(b_name)
                end
                if orig_t = old_var_type
                  @var_types[b_name] = orig_t
                else
                  @var_types.delete(b_name)
                end
              end
              allocator.free_temp(stream_reg)
              return dest
            else
              instructions << Instruction.encode_abc(Opcode::Move, dest, stream_reg, 0_u8)
              allocator.free_temp(stream_reg)
              return dest
            end
          end
        end
      end

      # =======================================================================
      # 1b. Citrine::VFS Optical Layout, Replica & HDD Cache API
      # =======================================================================
      if clean_obj == "VFS" || clean_obj == "Citrine::VFS"
        case node.name
        when "resolve_lba"
          if node.args.size == 1
            op_r = emit_int32_const_reg(0, allocator, instructions)
            p_r = compile_node(node.args[0], allocator, instructions, fn)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            emit_native_call(NativeId::VfsControl, [op_r, p_r, z_r], allocator, instructions, dest)
            [op_r, p_r, z_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "last_optical_lba"
          if node.args.empty?
            op_r = emit_int32_const_reg(1, allocator, instructions)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            emit_native_call(NativeId::VfsControl, [op_r, z_r, z_r], allocator, instructions, dest)
            allocator.free_temp(op_r)
            allocator.free_temp(z_r)
            return dest
          end
        when "last_optical_lba=", "set_last_optical_lba"
          if node.args.size == 1
            op_r = emit_int32_const_reg(2, allocator, instructions)
            v_r = compile_node(node.args[0], allocator, instructions, fn)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            emit_native_call(NativeId::VfsControl, [op_r, v_r, z_r], allocator, instructions, dest)
            [op_r, v_r, z_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "set_active_zone", "active_zone="
          if node.args.size == 1
            op_r = emit_int32_const_reg(3, allocator, instructions)
            v_r = compile_node(node.args[0], allocator, instructions, fn)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            emit_native_call(NativeId::VfsControl, [op_r, v_r, z_r], allocator, instructions, dest)
            [op_r, v_r, z_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "active_zone"
          if node.args.empty?
            op_r = emit_int32_const_reg(4, allocator, instructions)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            emit_native_call(NativeId::VfsControl, [op_r, z_r, z_r], allocator, instructions, dest)
            allocator.free_temp(op_r)
            allocator.free_temp(z_r)
            return dest
          end
        when "host_override="
          if node.args.size == 1
            op_r = emit_int32_const_reg(5, allocator, instructions)
            v_r = compile_node(node.args[0], allocator, instructions, fn)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            res_r = emit_native_call(NativeId::VfsControl, [op_r, v_r, z_r], allocator, instructions)
            instructions << Instruction.encode_cmp(CompareSubOp::Ne, dest, res_r, z_r)
            [op_r, v_r, z_r, res_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "last_resolved_size"
          if node.args.empty?
            op_r = emit_int32_const_reg(6, allocator, instructions)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            emit_native_call(NativeId::VfsControl, [op_r, z_r, z_r], allocator, instructions, dest)
            allocator.free_temp(op_r)
            allocator.free_temp(z_r)
            return dest
          end
        when "hdd_cache_enabled="
          if node.args.size == 1
            op_r = emit_int32_const_reg(7, allocator, instructions)
            v_r = compile_node(node.args[0], allocator, instructions, fn)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            res_r = emit_native_call(NativeId::VfsControl, [op_r, v_r, z_r], allocator, instructions)
            instructions << Instruction.encode_cmp(CompareSubOp::Ne, dest, res_r, z_r)
            [op_r, v_r, z_r, res_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "clear_hdd_cache!"
          op_r = emit_int32_const_reg(7, allocator, instructions)
          z_r = emit_int32_const_reg(0, allocator, instructions)
          dummy_r = emit_native_call(NativeId::VfsControl, [op_r, z_r, z_r], allocator, instructions)
          instructions << Instruction.encode_load_bool(dest, true)
          [op_r, z_r, dummy_r].each { |r| allocator.free_temp(r) }
          return dest
        when "hdd_cache_enabled?"
          if node.args.empty?
            op_r = emit_int32_const_reg(8, allocator, instructions)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            res_r = emit_native_call(NativeId::VfsControl, [op_r, z_r, z_r], allocator, instructions)
            instructions << Instruction.encode_cmp(CompareSubOp::Ne, dest, res_r, z_r)
            [op_r, z_r, res_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "install_to_hdd"
          if node.args.size >= 1
            op_r = emit_int32_const_reg(9, allocator, instructions)
            p_r = compile_node(node.args[0], allocator, instructions, fn)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            res_r = emit_native_call(NativeId::VfsControl, [op_r, p_r, z_r], allocator, instructions)
            instructions << Instruction.encode_cmp(CompareSubOp::Ne, dest, res_r, z_r)
            [op_r, p_r, z_r, res_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "read_sectors"
          if node.args.size == 3
            lba_r = compile_node(node.args[0], allocator, instructions, fn)
            cnt_r = compile_node(node.args[1], allocator, instructions, fn)
            buf_r = compile_sector_buffer_ptr(node.args[2], allocator, instructions, fn)
            emit_native_call(NativeId::CdvdReadSectors, [lba_r, cnt_r, buf_r], allocator, instructions, dest)
            [lba_r, cnt_r, buf_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        end
      end

      # =======================================================================
      # 2. Dir API (`Dir` / `Citrine::Dir`)
      # =======================================================================
      if clean_obj == "Dir" || clean_obj == "Citrine::Dir"
        case node.name
        when "exists?"
          if node.args.size == 1
            p_reg = compile_node(node.args[0], allocator, instructions, fn)
            sz_r = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(sz_r, p_reg, NativeId::FsSize))
            dir_code = emit_int32_const_reg(-2, allocator, instructions)
            instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, sz_r, dir_code)
            [p_reg, sz_r, dir_code].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "mkdir", "mkdir_p"
          if node.args.size == 1
            p_reg = compile_node(node.args[0], allocator, instructions, fn)
            instructions << Instruction.new(Instruction.call_native_raw(dest, p_reg, NativeId::FsMkdir))
            allocator.free_temp(p_reg)
            return dest
          end
        when "children", "entries"
          if node.args.size == 1
            p_reg = compile_node(node.args[0], allocator, instructions, fn)
            instructions << Instruction.new(Instruction.call_native_raw(dest, p_reg, NativeId::FsListDir))
            allocator.free_temp(p_reg)
            return dest
          end
        end
      end

      # =======================================================================
      # 3. MemoryCard API (`MemoryCard` / `Citrine::MemoryCard`) — mc0: & mc1:
      # =======================================================================
      if clean_obj == "MemoryCard" || clean_obj == "Citrine::MemoryCard"
        case node.name
        when "present?", "formatted?", "free_space", "free_bytes", "card_type"
          port_reg = node.args.size >= 1 ? compile_node(node.args[0], allocator, instructions, fn) : emit_int32_const_reg(0, allocator, instructions)
          qkind = case node.name
                  when "present?"                 then 0
                  when "formatted?"               then 1
                  when "free_space", "free_bytes" then 2
                  else                                 3
                  end
          q_reg = emit_int32_const_reg(qkind, allocator, instructions)
          seq = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq, port_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, q_reg, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::McGetInfo))
          allocator.free_temp(seq)
          allocator.free_temp((seq + 1).to_u8)
          allocator.free_temp(port_reg)
          allocator.free_temp(q_reg)
          return dest
        when "format"
          port_reg = node.args.size >= 1 ? compile_node(node.args[0], allocator, instructions, fn) : emit_int32_const_reg(0, allocator, instructions)
          instructions << Instruction.new(Instruction.call_native_raw(dest, port_reg, NativeId::McFormat))
          allocator.free_temp(port_reg)
          return dest
        when "write_icon_sys"
          if node.args.size >= 2
            dir_reg = compile_node(node.args[0], allocator, instructions, fn)
            title_reg = compile_node(node.args[1], allocator, instructions, fn)
            port_reg = node.args.size >= 3 ? compile_node(node.args[2], allocator, instructions, fn) : emit_int32_const_reg(0, allocator, instructions)
            seq = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq, port_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, dir_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 2).to_u8, title_reg, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::McWriteIconSys))
            3.times { |i| allocator.free_temp((seq + i).to_u8) }
            [dir_reg, title_reg, port_reg].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "save_path"
          if node.args.size >= 2
            dir_reg = compile_node(node.args[0], allocator, instructions, fn)
            file_reg = compile_node(node.args[1], allocator, instructions, fn)
            port_reg = node.args.size >= 3 ? compile_node(node.args[2], allocator, instructions, fn) : emit_int32_const_reg(0, allocator, instructions)
            path_reg = build_mc_path_reg(port_reg, dir_reg, file_reg, allocator, instructions)
            instructions << Instruction.encode_abc(Opcode::Move, dest, path_reg, 0_u8)
            [dir_reg, file_reg, port_reg, path_reg].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "save"
          # MemoryCard.save(dir, filename, data, title = "Citrine Save", port = 0) -> Bool
          if node.args.size >= 3
            dir_reg = compile_node(node.args[0], allocator, instructions, fn)
            file_reg = compile_node(node.args[1], allocator, instructions, fn)
            buf_reg, len_reg = compile_raw_buffer_ptr_and_len(node.args[2], allocator, instructions, fn)
            title_reg = node.args.size >= 4 ? compile_node(node.args[3], allocator, instructions, fn) : emit_string_const_reg("Citrine Save", allocator, instructions)
            port_reg = node.args.size >= 5 ? compile_node(node.args[4], allocator, instructions, fn) : emit_int32_const_reg(0, allocator, instructions)

            dir_path_r = build_mc_path_reg(port_reg, dir_reg, nil, allocator, instructions)
            dummy = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(dummy, dir_path_r, NativeId::FsMkdir))

            icon_name_r = emit_string_const_reg("icon.sys", allocator, instructions)
            icon_path_r = build_mc_path_reg(port_reg, dir_reg, icon_name_r, allocator, instructions)
            allocator.free_temp(icon_name_r)
            has_icon_r = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(has_icon_r, icon_path_r, NativeId::FsExists))
            allocator.free_temp(icon_path_r)
            skip_icon_j = instructions.size
            instructions << Instruction.encode_jump_if_true(has_icon_r, 0_i16)
            seq_ic = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq_ic, port_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_ic + 1).to_u8, dir_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_ic + 2).to_u8, title_reg, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_ic, NativeId::McWriteIconSys))
            3.times { |i| allocator.free_temp((seq_ic + i).to_u8) }
            instructions[skip_icon_j] = Instruction.encode_jump_if_true(has_icon_r, (instructions.size - skip_icon_j - 1).to_i16)
            allocator.free_temp(has_icon_r)

            file_path_r = build_mc_path_reg(port_reg, dir_reg, file_reg, allocator, instructions)
            seq_wr = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq_wr, file_path_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_wr + 1).to_u8, buf_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_wr + 2).to_u8, len_reg, 0_u8)
            wr_res_r = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(wr_res_r, seq_wr, NativeId::FsWriteFile))
            3.times { |i| allocator.free_temp((seq_wr + i).to_u8) }
            zero_r = emit_int32_const_reg(0, allocator, instructions)
            instructions << Instruction.encode_cmp(CompareSubOp::Ge, dest, wr_res_r, zero_r)

            [dir_reg, file_reg, buf_reg, len_reg, title_reg, port_reg, dir_path_r, dummy, file_path_r, wr_res_r, zero_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "load"
          if node.args.size >= 2
            dir_reg = compile_node(node.args[0], allocator, instructions, fn)
            file_reg = compile_node(node.args[1], allocator, instructions, fn)
            port_reg = node.args.size >= 3 ? compile_node(node.args[2], allocator, instructions, fn) : emit_int32_const_reg(0, allocator, instructions)
            path_reg = build_mc_path_reg(port_reg, dir_reg, file_reg, allocator, instructions)
            instructions << Instruction.new(Instruction.call_native_raw(dest, path_reg, NativeId::FsReadFile))
            [dir_reg, file_reg, port_reg, path_reg].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "load_bytes"
          if node.args.size >= 2
            dir_reg = compile_node(node.args[0], allocator, instructions, fn)
            file_reg = compile_node(node.args[1], allocator, instructions, fn)
            port_reg = node.args.size >= 3 ? compile_node(node.args[2], allocator, instructions, fn) : emit_int32_const_reg(0, allocator, instructions)
            path_reg = build_mc_path_reg(port_reg, dir_reg, file_reg, allocator, instructions)

            sz_reg = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(sz_reg, path_reg, NativeId::FsSize))
            zero_r = emit_int32_const_reg(0, allocator, instructions)
            exists_r = allocator.alloc_temp
            instructions << Instruction.encode_cmp(CompareSubOp::Ge, exists_r, sz_reg, zero_r)
            instructions << Instruction.encode_load_nil(dest)
            j_missing = instructions.size
            instructions << Instruction.encode_jump_if_false(exists_r, 0_i16)

            alloc_sz = allocator.alloc_temp
            one_r = emit_int32_const_reg(1, allocator, instructions)
            is_pos = allocator.alloc_temp
            instructions << Instruction.encode_cmp(CompareSubOp::Gt, is_pos, sz_reg, zero_r)
            instructions << Instruction.encode_abc(Opcode::Move, alloc_sz, one_r, 0_u8)
            j_pos = instructions.size
            instructions << Instruction.encode_jump_if_false(is_pos, 0_i16)
            instructions << Instruction.encode_abc(Opcode::Move, alloc_sz, sz_reg, 0_u8)
            instructions[j_pos] = Instruction.encode_jump_if_false(is_pos, (instructions.size - j_pos - 1).to_i16)

            ptr_reg = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(ptr_reg, alloc_sz, NativeId::PointerMallocAtomic))
            allocator.free_temp(alloc_sz)

            j_skip_rd = instructions.size
            instructions << Instruction.encode_jump_if_false(is_pos, 0_i16)
            seq_rd = allocator.alloc_contiguous(4)
            instructions << Instruction.encode_abc(Opcode::Move, seq_rd, path_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_rd + 1).to_u8, zero_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_rd + 2).to_u8, ptr_reg, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_rd + 3).to_u8, sz_reg, 0_u8)
            rd_got = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(rd_got, seq_rd, NativeId::FsReadChunk))
            allocator.free_temp(rd_got)
            4.times { |i| allocator.free_temp((seq_rd + i).to_u8) }
            instructions[j_skip_rd] = Instruction.encode_jump_if_false(is_pos, (instructions.size - j_skip_rd - 1).to_i16)

            seq_new = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_load_int(seq_new, TypeKind::Slice.value)
            instructions << Instruction.encode_load_int((seq_new + 1).to_u8, 4_u16)
            instructions << Instruction.encode_load_int((seq_new + 2).to_u8, 0_u16)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq_new, NativeId::ObjectNew))
            3.times { |i| allocator.free_temp((seq_new + i).to_u8) }

            [{0_u16, ptr_reg}, {1_u16, sz_reg}, {2_u16, one_r}, {3_u16, ptr_reg}].each do |(f_idx, f_reg)|
              seq_s = allocator.alloc_contiguous(3)
              instructions << Instruction.encode_abc(Opcode::Move, seq_s, dest, 0_u8)
              instructions << Instruction.encode_load_int((seq_s + 1).to_u8, f_idx)
              instructions << Instruction.encode_abc(Opcode::Move, (seq_s + 2).to_u8, f_reg, 0_u8)
              dummy = allocator.alloc_temp
              instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_s, NativeId::ObjectSetField))
              allocator.free_temp(dummy)
              3.times { |i| allocator.free_temp((seq_s + i).to_u8) }
            end

            instructions[j_missing] = Instruction.encode_jump_if_false(exists_r, (instructions.size - j_missing - 1).to_i16)
            [dir_reg, file_reg, port_reg, path_reg, sz_reg, zero_r, exists_r, one_r, is_pos, ptr_reg].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "exists?"
          if node.args.size >= 1
            dir_reg = compile_node(node.args[0], allocator, instructions, fn)
            file_reg = (node.args.size >= 2 && !(node.args[1].is_a?(Crystal::StringLiteral) && node.args[1].as(Crystal::StringLiteral).value.empty?)) ? compile_node(node.args[1], allocator, instructions, fn) : nil
            port_reg = node.args.size >= 3 ? compile_node(node.args[2], allocator, instructions, fn) : emit_int32_const_reg(0, allocator, instructions)
            path_reg = build_mc_path_reg(port_reg, dir_reg, file_reg, allocator, instructions)
            instructions << Instruction.new(Instruction.call_native_raw(dest, path_reg, NativeId::FsExists))
            allocator.free_temp(file_reg) if file_reg
            [dir_reg, port_reg, path_reg].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "delete"
          if node.args.size >= 2
            dir_reg = compile_node(node.args[0], allocator, instructions, fn)
            file_reg = compile_node(node.args[1], allocator, instructions, fn)
            port_reg = node.args.size >= 3 ? compile_node(node.args[2], allocator, instructions, fn) : emit_int32_const_reg(0, allocator, instructions)
            path_reg = build_mc_path_reg(port_reg, dir_reg, file_reg, allocator, instructions)
            instructions << Instruction.new(Instruction.call_native_raw(dest, path_reg, NativeId::FsDelete))
            [dir_reg, file_reg, port_reg, path_reg].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "list"
          dir_reg = (node.args.size >= 1 && !(node.args[0].is_a?(Crystal::StringLiteral) && node.args[0].as(Crystal::StringLiteral).value.empty?)) ? compile_node(node.args[0], allocator, instructions, fn) : nil
          port_reg = node.args.size >= 2 ? compile_node(node.args[1], allocator, instructions, fn) : emit_int32_const_reg(0, allocator, instructions)
          path_reg = build_mc_path_reg(port_reg, dir_reg, nil, allocator, instructions)
          instructions << Instruction.new(Instruction.call_native_raw(dest, path_reg, NativeId::FsListDir))
          allocator.free_temp(dir_reg) if dir_reg
          allocator.free_temp(port_reg)
          allocator.free_temp(path_reg)
          return dest
        end
      end

      # =======================================================================
      # 4. HDD API (`HDD` / `Citrine::HDD`) — DEV9 ATA + MBR/FAT32 (`hdd0:`)
      # =======================================================================
      if clean_obj == "HDD" || clean_obj == "Citrine::HDD"
        case node.name
        when "present?"
          return compile_peripheral_probe_flag(0x01, dest, allocator, instructions)
        when "total_sectors"
          f_reg = emit_int32_const_reg(1, allocator, instructions)
          instructions << Instruction.new(Instruction.call_native_raw(dest, f_reg, NativeId::PeripheralProbe))
          allocator.free_temp(f_reg)
          return dest
        when "capacity_mb"
          f_reg = emit_int32_const_reg(1, allocator, instructions)
          sec_r = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(sec_r, f_reg, NativeId::PeripheralProbe))
          sh_r = emit_int32_const_reg(11, allocator, instructions)
          instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Srl.value, dest, sec_r, sh_r)
          [f_reg, sec_r, sh_r].each { |r| allocator.free_temp(r) }
          return dest
        when "format_fat32", "format"
          dev_r = emit_int32_const_reg(0, allocator, instructions)
          lbl_r = node.args.size >= 1 ? compile_node(node.args[0], allocator, instructions, fn) : emit_string_const_reg("CITRINE", allocator, instructions)
          seq = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq, dev_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, lbl_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::Fat32Format))
          allocator.free_temp(seq)
          allocator.free_temp((seq + 1).to_u8)
          allocator.free_temp(dev_r)
          allocator.free_temp(lbl_r)
          return dest
        when "free_space_kb"
          dev_r = emit_int32_const_reg(0, allocator, instructions)
          instructions << Instruction.new(Instruction.call_native_raw(dest, dev_r, NativeId::Fat32FreeSpaceKB))
          allocator.free_temp(dev_r)
          return dest
        when "read_sectors", "write_sectors"
          if node.args.size == 3
            dev_r = emit_int32_const_reg(0, allocator, instructions)
            lba_r = compile_node(node.args[0], allocator, instructions, fn)
            cnt_r = compile_node(node.args[1], allocator, instructions, fn)
            ptr_r = compile_sector_buffer_ptr(node.args[2], allocator, instructions, fn)
            seq = allocator.alloc_contiguous(4)
            instructions << Instruction.encode_abc(Opcode::Move, seq, dev_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, lba_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 2).to_u8, cnt_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 3).to_u8, ptr_r, 0_u8)
            nid = node.name == "read_sectors" ? NativeId::BlockReadSectors : NativeId::BlockWriteSectors
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq, nid))
            4.times { |i| allocator.free_temp((seq + i).to_u8) }
            [dev_r, lba_r, cnt_r, ptr_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        end
      end

      # =======================================================================
      # 5. USB OHCI 1.1, HID Keyboard/Mouse, Mass Storage (`mass:`), & FireWire
      # =======================================================================
      if clean_obj == "USB" || clean_obj == "Citrine::USB"
        case node.name
        when "present?"
          return compile_peripheral_probe_flag(0x04, dest, allocator, instructions)
        when "keyboard_connected?"
          return compile_peripheral_probe_flag(0x08, dest, allocator, instructions)
        when "mouse_connected?"
          return compile_peripheral_probe_flag(0x10, dest, allocator, instructions)
        when "mass_storage_connected?"
          return compile_peripheral_probe_flag(0x20, dest, allocator, instructions)
        when "eyetoy_connected?"
          return compile_peripheral_probe_flag(0x80, dest, allocator, instructions)
        when "ohci_revision"
          f_reg = emit_int32_const_reg(2, allocator, instructions)
          instructions << Instruction.new(Instruction.call_native_raw(dest, f_reg, NativeId::PeripheralProbe))
          allocator.free_temp(f_reg)
          return dest
        when "mass_total_sectors"
          f_reg = emit_int32_const_reg(3, allocator, instructions)
          instructions << Instruction.new(Instruction.call_native_raw(dest, f_reg, NativeId::PeripheralProbe))
          allocator.free_temp(f_reg)
          return dest
        when "mass_capacity_mb"
          f_reg = emit_int32_const_reg(3, allocator, instructions)
          sec_r = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(sec_r, f_reg, NativeId::PeripheralProbe))
          sh_r = emit_int32_const_reg(11, allocator, instructions)
          instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Srl.value, dest, sec_r, sh_r)
          [f_reg, sec_r, sh_r].each { |r| allocator.free_temp(r) }
          return dest
        when "poll"
          instructions << Instruction.new(Instruction.call_native_raw(dest, 0_u8, NativeId::UsbPollHid))
          return dest
        when "format_fat32", "format"
          dev_r = emit_int32_const_reg(1, allocator, instructions)
          lbl_r = node.args.size >= 1 ? compile_node(node.args[0], allocator, instructions, fn) : emit_string_const_reg("PS2USB", allocator, instructions)
          seq = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq, dev_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, lbl_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::Fat32Format))
          allocator.free_temp(seq)
          allocator.free_temp((seq + 1).to_u8)
          allocator.free_temp(dev_r)
          allocator.free_temp(lbl_r)
          return dest
        when "free_space_kb"
          dev_r = emit_int32_const_reg(1, allocator, instructions)
          instructions << Instruction.new(Instruction.call_native_raw(dest, dev_r, NativeId::Fat32FreeSpaceKB))
          allocator.free_temp(dev_r)
          return dest
        when "read_sectors", "write_sectors"
          if node.args.size == 3
            dev_r = emit_int32_const_reg(1, allocator, instructions)
            lba_r = compile_node(node.args[0], allocator, instructions, fn)
            cnt_r = compile_node(node.args[1], allocator, instructions, fn)
            ptr_r = compile_sector_buffer_ptr(node.args[2], allocator, instructions, fn)
            seq = allocator.alloc_contiguous(4)
            instructions << Instruction.encode_abc(Opcode::Move, seq, dev_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, lba_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 2).to_u8, cnt_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 3).to_u8, ptr_r, 0_u8)
            nid = node.name == "read_sectors" ? NativeId::BlockReadSectors : NativeId::BlockWriteSectors
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq, nid))
            4.times { |i| allocator.free_temp((seq + i).to_u8) }
            [dev_r, lba_r, cnt_r, ptr_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        end
      end

      if clean_obj == "Keyboard" || clean_obj == "Input::Keyboard" || clean_obj == "Citrine::Input::Keyboard"
        case node.name
        when "connected?"
          return compile_peripheral_probe_flag(0x08, dest, allocator, instructions)
        when "poll"
          instructions << Instruction.new(Instruction.call_native_raw(dest, 0_u8, NativeId::UsbPollHid))
          return dest
        when "modifiers"
          sc_r = emit_int32_const_reg(0, allocator, instructions)
          md_r = emit_int32_const_reg(3, allocator, instructions)
          seq = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq, sc_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, md_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::UsbKeyQuery))
          allocator.free_temp(seq)
          allocator.free_temp((seq + 1).to_u8)
          allocator.free_temp(sc_r)
          allocator.free_temp(md_r)
          return dest
        when "key_down?", "key_pressed?", "key_released?"
          if node.args.size == 1
            sc_r = compile_usb_hid_key_reg(node.args[0], allocator, instructions, fn)
            mode_val = case node.name
                       when "key_down?"    then 0
                       when "key_pressed?" then 1
                       else                     2
                       end
            md_r = emit_int32_const_reg(mode_val, allocator, instructions)
            seq = allocator.alloc_contiguous(2)
            instructions << Instruction.encode_abc(Opcode::Move, seq, sc_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, md_r, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::UsbKeyQuery))
            allocator.free_temp(seq)
            allocator.free_temp((seq + 1).to_u8)
            allocator.free_temp(sc_r)
            allocator.free_temp(md_r)
            return dest
          end
        end
      end

      if clean_obj == "Mouse" || clean_obj == "Input::Mouse" || clean_obj == "Citrine::Input::Mouse"
        case node.name
        when "connected?"
          return compile_peripheral_probe_flag(0x10, dest, allocator, instructions)
        when "poll"
          instructions << Instruction.new(Instruction.call_native_raw(dest, 0_u8, NativeId::UsbPollHid))
          return dest
        when "x", "y", "delta_x", "delta_y", "buttons", "wheel"
          fid = case node.name
                when "x"       then 0
                when "y"       then 1
                when "delta_x" then 2
                when "delta_y" then 3
                when "buttons" then 4
                else                5
                end
          f_reg = emit_int32_const_reg(fid, allocator, instructions)
          instructions << Instruction.new(Instruction.call_native_raw(dest, f_reg, NativeId::UsbMouseQuery))
          allocator.free_temp(f_reg)
          return dest
        when "button_down?"
          if node.args.size == 1
            btn_r = compile_node(node.args[0], allocator, instructions, fn)
            f_reg = emit_int32_const_reg(4, allocator, instructions)
            btns_r = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(btns_r, f_reg, NativeId::UsbMouseQuery))
            one_r = emit_int32_const_reg(1, allocator, instructions)
            mask_r = allocator.alloc_temp
            and_r = allocator.alloc_temp
            zero_r = emit_int32_const_reg(0, allocator, instructions)
            instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, mask_r, one_r, btn_r)
            instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, and_r, btns_r, mask_r)
            instructions << Instruction.encode_cmp(CompareSubOp::Ne, dest, and_r, zero_r)
            [btn_r, f_reg, btns_r, one_r, mask_r, and_r, zero_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        end
      end

      if clean_obj == "FireWire" || clean_obj == "Citrine::FireWire" || clean_obj == "ILink" || clean_obj == "Citrine::ILink"
        case node.name
        when "present?"
          return compile_peripheral_probe_flag(0x40, dest, allocator, instructions)
        when "controller_version"
          f_reg = emit_int32_const_reg(4, allocator, instructions)
          instructions << Instruction.new(Instruction.call_native_raw(dest, f_reg, NativeId::PeripheralProbe))
          allocator.free_temp(f_reg)
          return dest
        end
      end

      # =======================================================================
      # 5b. Sony EyeToy USB Camera & Microphone (`EyeToy` / `Citrine::EyeToy`)
      # =======================================================================
      if clean_obj == "EyeToy" || clean_obj == "Citrine::EyeToy"
        emit_et_ctl = ->(op_code : Int32, a1_reg : UInt8?, a2_reg : UInt8?, out_reg : UInt8) {
          op_r = emit_int32_const_reg(op_code, allocator, instructions)
          r1 = a1_reg || emit_int32_const_reg(0, allocator, instructions)
          r2 = a2_reg || emit_int32_const_reg(0, allocator, instructions)
          seq_et = allocator.alloc_contiguous(3)
          instructions << Instruction.encode_abc(Opcode::Move, seq_et, op_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_et + 1).to_u8, r1, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_et + 2).to_u8, r2, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(out_reg, seq_et, NativeId::EyeToyControl))
          3.times { |i| allocator.free_temp((seq_et + i).to_u8) }
          allocator.free_temp(op_r)
          allocator.free_temp(r1) unless a1_reg
          allocator.free_temp(r2) unless a2_reg
        }

        case node.name
        when "present?", "connected?"
          raw_p = allocator.alloc_temp
          emit_et_ctl.call(0, nil, nil, raw_p)
          z_r = emit_int32_const_reg(0, allocator, instructions)
          instructions << Instruction.encode_cmp(CompareSubOp::Ne, dest, raw_p, z_r)
          allocator.free_temp(raw_p)
          allocator.free_temp(z_r)
          return dest
        when "vendor_id"
          emit_et_ctl.call(10, nil, nil, dest)
          return dest
        when "product_id"
          emit_et_ctl.call(11, nil, nil, dest)
          return dest
        when "sensor_id"
          emit_et_ctl.call(17, nil, nil, dest)
          return dest
        when "width"
          emit_et_ctl.call(12, nil, nil, dest)
          return dest
        when "height"
          emit_et_ctl.call(13, nil, nil, dest)
          return dest
        when "frame_seq"
          emit_et_ctl.call(16, nil, nil, dest)
          return dest
        when "led?"
          raw_l = allocator.alloc_temp
          emit_et_ctl.call(14, nil, nil, raw_l)
          z_r = emit_int32_const_reg(0, allocator, instructions)
          instructions << Instruction.encode_cmp(CompareSubOp::Ne, dest, raw_l, z_r)
          allocator.free_temp(raw_l)
          allocator.free_temp(z_r)
          return dest
        when "led=", "set_led"
          if node.args.size == 1
            on_r = compile_node(node.args[0], allocator, instructions, fn)
            reg_r = emit_int32_const_reg(0x71, allocator, instructions)
            rc_r = allocator.alloc_temp
            emit_et_ctl.call(2, reg_r, on_r, rc_r)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, rc_r, z_r)
            [on_r, reg_r, rc_r, z_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "read_reg"
          if node.args.size == 1
            reg_r = compile_node(node.args[0], allocator, instructions, fn)
            emit_et_ctl.call(1, reg_r, nil, dest)
            allocator.free_temp(reg_r)
            return dest
          end
        when "write_reg"
          if node.args.size == 2
            reg_r = compile_node(node.args[0], allocator, instructions, fn)
            val_r = compile_node(node.args[1], allocator, instructions, fn)
            emit_et_ctl.call(2, reg_r, val_r, dest)
            allocator.free_temp(reg_r)
            allocator.free_temp(val_r)
            return dest
          end
        when "read_sensor_reg"
          if node.args.size == 1
            reg_r = compile_node(node.args[0], allocator, instructions, fn)
            emit_et_ctl.call(3, reg_r, nil, dest)
            allocator.free_temp(reg_r)
            return dest
          end
        when "write_sensor_reg"
          if node.args.size == 2
            reg_r = compile_node(node.args[0], allocator, instructions, fn)
            val_r = compile_node(node.args[1], allocator, instructions, fn)
            emit_et_ctl.call(4, reg_r, val_r, dest)
            allocator.free_temp(reg_r)
            allocator.free_temp(val_r)
            return dest
          end
        when "gain", "saturation", "contrast", "brightness"
          s_reg_num = case node.name
                      when "gain"       then 0x00
                      when "saturation" then 0x03
                      when "contrast"   then 0x05
                      else                   0x06
                      end
          reg_r = emit_int32_const_reg(s_reg_num, allocator, instructions)
          emit_et_ctl.call(3, reg_r, nil, dest)
          allocator.free_temp(reg_r)
          return dest
        when "gain=", "saturation=", "contrast=", "brightness="
          if node.args.size == 1
            s_reg_num = case node.name
                        when "gain="       then 0x00
                        when "saturation=" then 0x03
                        when "contrast="   then 0x05
                        else                    0x06
                        end
            reg_r = emit_int32_const_reg(s_reg_num, allocator, instructions)
            val_r = compile_node(node.args[0], allocator, instructions, fn)
            rc_r = allocator.alloc_temp
            emit_et_ctl.call(4, reg_r, val_r, rc_r)
            instructions << Instruction.encode_abc(Opcode::Move, dest, val_r, 0_u8)
            [reg_r, val_r, rc_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "mirror?"
          reg_r = emit_int32_const_reg(0x12, allocator, instructions)
          coma_r = allocator.alloc_temp
          emit_et_ctl.call(3, reg_r, nil, coma_r)
          m_bit = emit_int32_const_reg(0x40, allocator, instructions)
          and_r = allocator.alloc_temp
          z_r = emit_int32_const_reg(0, allocator, instructions)
          instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, and_r, coma_r, m_bit)
          instructions << Instruction.encode_cmp(CompareSubOp::Ne, dest, and_r, z_r)
          [reg_r, coma_r, m_bit, and_r, z_r].each { |r| allocator.free_temp(r) }
          return dest
        when "mirror="
          if node.args.size == 1
            on_r = compile_node(node.args[0], allocator, instructions, fn)
            reg_r = emit_int32_const_reg(0x12, allocator, instructions)
            coma_r = allocator.alloc_temp
            emit_et_ctl.call(3, reg_r, nil, coma_r)
            clr_m = emit_int32_const_reg(0xBF, allocator, instructions)
            instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, coma_r, coma_r, clr_m)
            j_off = instructions.size
            instructions << Instruction.encode_jump_if_false(on_r, 0_i16)
            set_m = emit_int32_const_reg(0x40, allocator, instructions)
            instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, coma_r, coma_r, set_m)
            allocator.free_temp(set_m)
            instructions[j_off] = Instruction.encode_jump_if_false(on_r, (instructions.size - j_off - 1).to_i16)
            rc_r = allocator.alloc_temp
            emit_et_ctl.call(4, reg_r, coma_r, rc_r)
            instructions << Instruction.encode_abc(Opcode::Move, dest, on_r, 0_u8)
            [on_r, reg_r, coma_r, clr_m, rc_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "set_resolution"
          if node.args.size == 2
            w_r = compile_node(node.args[0], allocator, instructions, fn)
            h_r = compile_node(node.args[1], allocator, instructions, fn)
            sh4 = emit_int32_const_reg(4, allocator, instructions)
            sh3 = emit_int32_const_reg(3, allocator, instructions)
            hs_r = allocator.alloc_temp
            vs_r = allocator.alloc_temp
            instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Srl.value, hs_r, w_r, sh4)
            instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Srl.value, vs_r, h_r, sh3)
            r10 = emit_int32_const_reg(0x10, allocator, instructions)
            r11 = emit_int32_const_reg(0x11, allocator, instructions)
            rc1 = allocator.alloc_temp
            rc2 = allocator.alloc_temp
            emit_et_ctl.call(2, r10, hs_r, rc1)
            emit_et_ctl.call(2, r11, vs_r, rc2)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, rc2, z_r)
            [w_r, h_r, sh4, sh3, hs_r, vs_r, r10, r11, rc1, rc2, z_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "set_format"
          if node.args.size == 1
            arg0 = node.args[0]
            fmt_r = if arg0.is_a?(Crystal::SymbolLiteral) || arg0.is_a?(Crystal::StringLiteral)
                      s_up = (arg0.is_a?(Crystal::SymbolLiteral) ? arg0.value : arg0.as(Crystal::StringLiteral).value).upcase
                      emit_int32_const_reg(s_up == "MPEG" ? 0x42 : 0x33, allocator, instructions)
                    else
                      compile_node(arg0, allocator, instructions, fn)
                    end
            ra0 = emit_int32_const_reg(0xA0, allocator, instructions)
            rc_f = allocator.alloc_temp
            emit_et_ctl.call(2, ra0, fmt_r, rc_f)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            instructions << Instruction.encode_cmp(CompareSubOp::Eq, dest, rc_f, z_r)
            [fmt_r, ra0, rc_f, z_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "format_name"
          fc_r = allocator.alloc_temp
          emit_et_ctl.call(15, nil, nil, fc_r)
          mpeg_c = emit_int32_const_reg(0x42, allocator, instructions)
          is_mp = allocator.alloc_temp
          instructions << Instruction.encode_cmp(CompareSubOp::Eq, is_mp, fc_r, mpeg_c)
          jpg_s = emit_string_const_reg("JPEG", allocator, instructions)
          instructions << Instruction.encode_abc(Opcode::Move, dest, jpg_s, 0_u8)
          allocator.free_temp(jpg_s)
          j_jpg = instructions.size
          instructions << Instruction.encode_jump_if_false(is_mp, 0_i16)
          mpg_s = emit_string_const_reg("MPEG", allocator, instructions)
          instructions << Instruction.encode_abc(Opcode::Move, dest, mpg_s, 0_u8)
          allocator.free_temp(mpg_s)
          instructions[j_jpg] = Instruction.encode_jump_if_false(is_mp, (instructions.size - j_jpg - 1).to_i16)
          [fc_r, mpeg_c, is_mp].each { |r| allocator.free_temp(r) }
          return dest
        when "model_name"
          pid_r = allocator.alloc_temp
          emit_et_ctl.call(11, nil, nil, pid_r)
          z_r = emit_int32_const_reg(0, allocator, instructions)
          c_154 = emit_int32_const_reg(0x0154, allocator, instructions)
          c_a511 = emit_int32_const_reg(0xA511, allocator, instructions)
          cmp_r = allocator.alloc_temp
          def_s = emit_string_const_reg("Sony EyeToy SLEH-00031 (Namtai OV519)", allocator, instructions)
          instructions << Instruction.encode_abc(Opcode::Move, dest, def_s, 0_u8)
          allocator.free_temp(def_s)

          instructions << Instruction.encode_cmp(CompareSubOp::Eq, cmp_r, pid_r, z_r)
          j1 = instructions.size
          instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
          s_disc = emit_string_const_reg("Disconnected", allocator, instructions)
          instructions << Instruction.encode_abc(Opcode::Move, dest, s_disc, 0_u8)
          allocator.free_temp(s_disc)
          instructions[j1] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - j1 - 1).to_i16)

          instructions << Instruction.encode_cmp(CompareSubOp::Eq, cmp_r, pid_r, c_154)
          j2 = instructions.size
          instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
          s_logi = emit_string_const_reg("Sony EyeToy SLEH-00030 (Logitech OV519)", allocator, instructions)
          instructions << Instruction.encode_abc(Opcode::Move, dest, s_logi, 0_u8)
          allocator.free_temp(s_logi)
          instructions[j2] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - j2 - 1).to_i16)

          instructions << Instruction.encode_cmp(CompareSubOp::Eq, cmp_r, pid_r, c_a511)
          j3 = instructions.size
          instructions << Instruction.encode_jump_if_false(cmp_r, 0_i16)
          s_ov = emit_string_const_reg("OmniVision OV511+ USB Camera", allocator, instructions)
          instructions << Instruction.encode_abc(Opcode::Move, dest, s_ov, 0_u8)
          allocator.free_temp(s_ov)
          instructions[j3] = Instruction.encode_jump_if_false(cmp_r, (instructions.size - j3 - 1).to_i16)

          [pid_r, z_r, c_154, c_a511, cmp_r].each { |r| allocator.free_temp(r) }
          return dest
        when "start", "stop"
          is_start = node.name == "start"
          if0 = emit_int32_const_reg(0, allocator, instructions)
          alt_v = emit_int32_const_reg(is_start ? 4 : 0, allocator, instructions)
          if2 = emit_int32_const_reg(2, allocator, instructions)
          alt_a = emit_int32_const_reg(is_start ? 1 : 0, allocator, instructions)
          r_a = allocator.alloc_temp
          emit_et_ctl.call(5, if0, alt_v, dest)
          emit_et_ctl.call(5, if2, alt_a, r_a)
          [if0, alt_v, if2, alt_a, r_a].each { |r| allocator.free_temp(r) }
          return dest
        when "capture_frame", "capture_jpeg", "capture_raw_packet", "capture_audio_pcm"
          base_mode = case node.name
                      when "capture_raw_packet" then 1
                      when "capture_audio_pcm"  then 2
                      else                           0
                      end
          first_arg_t = node.args.empty? ? nil : infer_expr_type(node.args[0])
          returns_slice = node.args.empty? || (node.args.size == 1 && first_arg_t == "Int32")
          if returns_slice
            mode_r = emit_int32_const_reg(base_mode | 0x100, allocator, instructions)
            z_r = emit_int32_const_reg(0, allocator, instructions)
            max_r = if node.args.size == 1
                      compile_node(node.args[0], allocator, instructions, fn)
                    else
                      emit_int32_const_reg(base_mode == 2 ? 3200 : 32768, allocator, instructions)
                    end
            ptr_r = allocator.alloc_temp
            seq_c = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq_c, mode_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_c + 1).to_u8, z_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_c + 2).to_u8, max_r, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(ptr_r, seq_c, NativeId::EyeToyCapture))
            3.times { |i| allocator.free_temp((seq_c + i).to_u8) }
            [mode_r, z_r, max_r].each { |r| allocator.free_temp(r) }

            sz_r = allocator.alloc_temp
            emit_et_ctl.call(18, nil, nil, sz_r)
            one_r = emit_int32_const_reg(1, allocator, instructions)

            seq_new = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_load_int(seq_new, TypeKind::Slice.value)
            instructions << Instruction.encode_load_int((seq_new + 1).to_u8, 4_u16)
            instructions << Instruction.encode_load_int((seq_new + 2).to_u8, 0_u16)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq_new, NativeId::ObjectNew))
            3.times { |i| allocator.free_temp((seq_new + i).to_u8) }

            [{0_u16, ptr_r}, {1_u16, sz_r}, {2_u16, one_r}, {3_u16, ptr_r}].each do |(f_idx, f_reg)|
              seq_s = allocator.alloc_contiguous(3)
              instructions << Instruction.encode_abc(Opcode::Move, seq_s, dest, 0_u8)
              instructions << Instruction.encode_load_int((seq_s + 1).to_u8, f_idx)
              instructions << Instruction.encode_abc(Opcode::Move, (seq_s + 2).to_u8, f_reg, 0_u8)
              dummy = allocator.alloc_temp
              instructions << Instruction.new(Instruction.call_native_raw(dummy, seq_s, NativeId::ObjectSetField))
              allocator.free_temp(dummy)
              3.times { |i| allocator.free_temp((seq_s + i).to_u8) }
            end
            [ptr_r, sz_r, one_r].each { |r| allocator.free_temp(r) }
            return dest
          else
            mode_r = emit_int32_const_reg(base_mode, allocator, instructions)
            buf_r, len_r = if node.args.size >= 2
                             {compile_sector_buffer_ptr(node.args[0], allocator, instructions, fn), compile_node(node.args[1], allocator, instructions, fn)}
                           else
                             compile_raw_buffer_ptr_and_len(node.args[0], allocator, instructions, fn)
                           end
            seq_c = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq_c, mode_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_c + 1).to_u8, buf_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq_c + 2).to_u8, len_r, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq_c, NativeId::EyeToyCapture))
            3.times { |i| allocator.free_temp((seq_c + i).to_u8) }
            [mode_r, buf_r, len_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        end
      end

      # =======================================================================
      # 6. Network Adapter SMAP IPv4 / DHCP / UDP / TCP (`Net`, `UDPSocket`, `TCPSocket`)
      # =======================================================================
      if clean_obj == "Net" || clean_obj == "Citrine::Net"
        case node.name
        when "present?"
          return compile_peripheral_probe_flag(0x02, dest, allocator, instructions)
        when "mac_address"
          instructions << Instruction.new(Instruction.call_native_raw(dest, 0_u8, NativeId::NetMacString))
          return dest
        when "dhcp!"
          zero_r = emit_int32_const_reg(0, allocator, instructions)
          seq = allocator.alloc_contiguous(3)
          instructions << Instruction.encode_abc(Opcode::Move, seq, zero_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, zero_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 2).to_u8, zero_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::NetConfigure))
          3.times { |i| allocator.free_temp((seq + i).to_u8) }
          allocator.free_temp(zero_r)
          return dest
        when "configure"
          ip_r = node.args.size >= 1 ? compile_node(node.args[0], allocator, instructions, fn) : emit_int32_const_reg(0, allocator, instructions)
          mask_r = node.args.size >= 2 ? compile_node(node.args[1], allocator, instructions, fn) : emit_string_const_reg("255.255.255.0", allocator, instructions)
          gw_r = node.args.size >= 3 ? compile_node(node.args[2], allocator, instructions, fn) : emit_int32_const_reg(0, allocator, instructions)
          seq = allocator.alloc_contiguous(3)
          instructions << Instruction.encode_abc(Opcode::Move, seq, ip_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, mask_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 2).to_u8, gw_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::NetConfigure))
          3.times { |i| allocator.free_temp((seq + i).to_u8) }
          [ip_r, mask_r, gw_r].each { |r| allocator.free_temp(r) }
          return dest
        when "ip_address", "gateway", "subnet_mask"
          which = case node.name
                  when "ip_address" then 0
                  when "gateway"    then 1
                  else                   2
                  end
          w_reg = emit_int32_const_reg(which, allocator, instructions)
          instructions << Instruction.new(Instruction.call_native_raw(dest, w_reg, NativeId::NetGetIpString))
          allocator.free_temp(w_reg)
          return dest
        end
      end

      # UDPSocket / Citrine::Net::UdpSocket constructors
      if (clean_obj == "UDPSocket" || clean_obj == "UdpSocket" || clean_obj == "Net::UdpSocket" || clean_obj == "Citrine::Net::UdpSocket") && node.name == "new"
        port_r = node.args.size >= 1 ? compile_node(node.args[0], allocator, instructions, fn) : emit_int32_const_reg(0, allocator, instructions)
        instructions << Instruction.new(Instruction.call_native_raw(dest, port_r, NativeId::UdpOpen))
        allocator.free_temp(port_r)
        return dest
      end

      # TCPSocket / Citrine::Net::TcpSocket constructors
      if (clean_obj == "TCPSocket" || clean_obj == "TcpSocket" || clean_obj == "Net::TcpSocket" || clean_obj == "Citrine::Net::TcpSocket") && node.name == "new"
        if node.args.empty?
          resv_r = emit_int32_const_reg(-2, allocator, instructions)
          instructions << Instruction.new(Instruction.call_native_raw(dest, resv_r, NativeId::UdpOpen))
          allocator.free_temp(resv_r)
          return dest
        elsif node.args.size >= 2
          host_r = compile_node(node.args[0], allocator, instructions, fn)
          port_r = compile_node(node.args[1], allocator, instructions, fn)
          tmo_r = node.args.size >= 3 ? compile_node(node.args[2], allocator, instructions, fn) : emit_int32_const_reg(500, allocator, instructions)
          seq = allocator.alloc_contiguous(3)
          instructions << Instruction.encode_abc(Opcode::Move, seq, host_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, port_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 2).to_u8, tmo_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::TcpConnect))
          3.times { |i| allocator.free_temp((seq + i).to_u8) }
          [host_r, port_r, tmo_r].each { |r| allocator.free_temp(r) }
          return dest
        end
      end

      # Socket instance methods
      is_udp_sock = recv_type == "UDPSocket" || recv_type == "UdpSocket" || recv_type == "Net::UdpSocket" || recv_type == "Citrine::Net::UdpSocket"
      is_tcp_sock = recv_type == "TCPSocket" || recv_type == "TcpSocket" || recv_type == "Net::TcpSocket" || recv_type == "Citrine::Net::TcpSocket"

      if node.obj && is_udp_sock
        case node.name
        when "bind"
          if node.args.size >= 1
            sock_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
            port_arg = node.args.size >= 2 ? node.args[1] : node.args[0]
            port_r = compile_node(port_arg, allocator, instructions, fn)
            sh16 = emit_int32_const_reg(16, allocator, instructions)
            hi_r = allocator.alloc_temp
            packed_r = allocator.alloc_temp
            instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, hi_r, sock_r, sh16)
            instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, packed_r, hi_r, port_r)
            instructions << Instruction.new(Instruction.call_native_raw(dest, packed_r, NativeId::UdpOpen))
            [sock_r, port_r, sh16, hi_r, packed_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "send_to", "send"
          if node.args.size == 3
            sock_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
            data_r = compile_node(node.args[0], allocator, instructions, fn)
            host_r = compile_node(node.args[1], allocator, instructions, fn)
            port_r = compile_node(node.args[2], allocator, instructions, fn)
            seq = allocator.alloc_contiguous(4)
            instructions << Instruction.encode_abc(Opcode::Move, seq, sock_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, host_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 2).to_u8, port_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 3).to_u8, data_r, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::UdpSendTo))
            4.times { |i| allocator.free_temp((seq + i).to_u8) }
            [sock_r, data_r, host_r, port_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "receive"
          sock_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          tmo_r = node.args.size >= 1 ? compile_node(node.args[0], allocator, instructions, fn) : emit_int32_const_reg(500, allocator, instructions)
          seq = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq, sock_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, tmo_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::UdpRecv))
          allocator.free_temp(seq)
          allocator.free_temp((seq + 1).to_u8)
          allocator.free_temp(sock_r)
          allocator.free_temp(tmo_r)
          return dest
        when "close"
          sock_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          minus1_r = emit_int32_const_reg(-1, allocator, instructions)
          seq = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq, sock_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, minus1_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::TcpRecvOrClose))
          allocator.free_temp(seq)
          allocator.free_temp((seq + 1).to_u8)
          allocator.free_temp(sock_r)
          allocator.free_temp(minus1_r)
          return dest
        end
      end

      if node.obj && is_tcp_sock
        case node.name
        when "connect"
          if node.args.size >= 2
            sock_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
            host_r = compile_node(node.args[0], allocator, instructions, fn)
            port_r = compile_node(node.args[1], allocator, instructions, fn)
            tmo_r = node.args.size >= 3 ? compile_node(node.args[2], allocator, instructions, fn) : emit_int32_const_reg(500, allocator, instructions)
            sh16 = emit_int32_const_reg(16, allocator, instructions)
            hi_r = allocator.alloc_temp
            packed_port = allocator.alloc_temp
            instructions << Instruction.encode_rrr(Opcode::Shift, ShiftSubOp::Sll.value, hi_r, sock_r, sh16)
            instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::Or.value, packed_port, hi_r, port_r)
            seq = allocator.alloc_contiguous(3)
            instructions << Instruction.encode_abc(Opcode::Move, seq, host_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, packed_port, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 2).to_u8, tmo_r, 0_u8)
            res_r = allocator.alloc_temp
            instructions << Instruction.new(Instruction.call_native_raw(res_r, seq, NativeId::TcpConnect))
            zero_r = emit_int32_const_reg(0, allocator, instructions)
            instructions << Instruction.encode_cmp(CompareSubOp::Gt, dest, res_r, zero_r)
            3.times { |i| allocator.free_temp((seq + i).to_u8) }
            [sock_r, host_r, port_r, tmo_r, sh16, hi_r, packed_port, res_r, zero_r].each { |r| allocator.free_temp(r) }
            return dest
          end
        when "connected?"
          sock_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          zero_r = emit_int32_const_reg(0, allocator, instructions)
          q_r = emit_int32_const_reg(-2, allocator, instructions)
          seq = allocator.alloc_contiguous(3)
          instructions << Instruction.encode_abc(Opcode::Move, seq, zero_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, sock_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 2).to_u8, q_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::TcpConnect))
          3.times { |i| allocator.free_temp((seq + i).to_u8) }
          [sock_r, zero_r, q_r].each { |r| allocator.free_temp(r) }
          return dest
        when "send", "<<"
          if node.args.size == 1
            sock_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
            data_r = compile_node(node.args[0], allocator, instructions, fn)
            seq = allocator.alloc_contiguous(2)
            instructions << Instruction.encode_abc(Opcode::Move, seq, sock_r, 0_u8)
            instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, data_r, 0_u8)
            instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::TcpSend))
            allocator.free_temp(seq)
            allocator.free_temp((seq + 1).to_u8)
            allocator.free_temp(sock_r)
            allocator.free_temp(data_r)
            return dest
          end
        when "receive", "gets"
          sock_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          tmo_r = node.args.size >= 1 ? compile_node(node.args[0], allocator, instructions, fn) : emit_int32_const_reg(500, allocator, instructions)
          seq = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq, sock_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, tmo_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::TcpRecvOrClose))
          allocator.free_temp(seq)
          allocator.free_temp((seq + 1).to_u8)
          allocator.free_temp(sock_r)
          allocator.free_temp(tmo_r)
          return dest
        when "close"
          sock_r = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          minus1_r = emit_int32_const_reg(-1, allocator, instructions)
          seq = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq, sock_r, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq + 1).to_u8, minus1_r, 0_u8)
          instructions << Instruction.new(Instruction.call_native_raw(dest, seq, NativeId::TcpRecvOrClose))
          allocator.free_temp(seq)
          allocator.free_temp((seq + 1).to_u8)
          allocator.free_temp(sock_r)
          allocator.free_temp(minus1_r)
          return dest
        end
      end

      nil
    end
  end
end
