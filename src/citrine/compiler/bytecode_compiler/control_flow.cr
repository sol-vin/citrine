require "compiler/crystal/syntax"
require "./types"
require "../opcode"
require "../register_alloc"

module Citrine
  class BytecodeCompiler
    private def compile_main_loop(
      call_node : Crystal::Call,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      ctx_name : String? = nil
      if named = call_node.named_args
        named.each do |na|
          if na.name == "context"
            ctx_name = extract_name(na.value)
          end
        end
      end
      if ctx_name.nil? && call_node.args.size > 0
        ctx_name = extract_name(call_node.args.first)
      end
      if ctx_name.nil?
        if (p = @program) && p.vm_contexts.size > 0
          ctx_name = p.vm_contexts.keys.first
        else
          ctx_name = "default"
        end
      end

      # Context switch native call before loop starts
      ctx_id = @program.try(&.vm_contexts[ctx_name]?.try(&.id)) || 1_u16
      subsys_mask = compute_subsys_mask(ctx_name)

      ctx_reg = allocator.alloc_temp
      mask_reg = allocator.alloc_temp
      instructions << Instruction.encode_load_int(ctx_reg, ctx_id.to_u16)
      instructions << Instruction.encode_load_int(mask_reg, (subsys_mask & 0xFFFF_u32).to_u16)
      instructions << Instruction.encode_call_native(ctx_reg, 2_u8, NativeId::ContextSet.value)
      allocator.free_temp(ctx_reg)
      allocator.free_temp(mask_reg)

      old_loop_ctx = @active_loop_context
      old_in_loop = @in_main_loop
      @active_loop_context = ctx_name
      @in_main_loop = true

      ret_reg = allocator.alloc_temp
      instructions << Instruction.encode_load_nil(ret_reg)

      brk_scope = BreakScope.new(ret_reg, @unwind_stack.size)
      exit_jumps = [] of Int32
      @break_scopes.push(brk_scope)
      @main_loop_exit_jumps.push(exit_jumps)

      loop_start_offset = instructions.size

      # Check window_open?
      cond_reg = allocator.alloc_temp
      native_id = NativeId::WindowOpen.value
      instructions << Instruction.encode_call_native(cond_reg, 0_u8, native_id)

      # Branch if false to exit
      jump_exit_idx = instructions.size
      instructions << Instruction.encode_jump_if_false(cond_reg, 0_i16)

      # Body (supports both `next` and `break`)
      body = call_node.block.not_nil!.body
      body_reg = compile_block_body(body, allocator, instructions, fn)
      allocator.free_temp(body_reg)

      # Loop back
      loop_end_offset = instructions.size
      back_offset = (loop_start_offset - loop_end_offset - 1).to_i16
      instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, back_offset)

      # Patch exit jump
      exit_offset = (instructions.size - jump_exit_idx - 1).to_i16
      instructions[jump_exit_idx] = Instruction.encode_jump_if_false(cond_reg, exit_offset)
      allocator.free_temp(cond_reg)

      # Patch all break / exit jumps!
      end_pos = instructions.size
      brk_scope.jumps.each do |j_idx|
        instructions[j_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - j_idx - 1).to_i16)
      end
      exit_jumps.each do |j_idx|
        instructions[j_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - j_idx - 1).to_i16)
      end
      @break_scopes.pop
      @main_loop_exit_jumps.pop

      @active_loop_context = old_loop_ctx
      @in_main_loop = old_in_loop

      ret_reg
    end

    private def validate_exhaustive_case(node : Crystal::Case, cond_type : String?)
      return unless node.exhaustive?
      return if node.else && !node.else.is_a?(Crystal::Nop)
      return unless cond_type

      clean_t = cond_type.strip.gsub(/^::/, "")

      # 1. Enum exhaustiveness (`case dir; in Direction::North; ...`)
      emap = @enums[clean_t]? || @enums[clean_t.split("::").last]?
      if emap
        covered = Set(String).new
        node.whens.each do |w|
          w.conds.each do |c|
            case c
            when Crystal::Path
              cname = c.names.join("::")
              return if cname == clean_t || cname == clean_t.split("::").last
              covered << c.names.last
            when Crystal::SymbolLiteral
              sym_low = c.value.downcase.gsub("_", "")
              emap.each_key do |mk|
                covered << mk if mk.downcase.gsub("_", "") == sym_low
              end
            when Crystal::Call
              if c.obj.is_a?(Crystal::ImplicitObj) && c.args.empty? && c.name.ends_with?("?")
                q_low = c.name.rstrip('?').downcase.gsub("_", "")
                emap.each_key do |mk|
                  covered << mk if mk.downcase.gsub("_", "") == q_low
                end
              end
            when Crystal::Underscore
              return
            end
          end
        end
        missing = emap.keys.reject { |mk| covered.includes?(mk) }
        unless missing.empty?
          compile_error("Exhaustive 'case ... in' for enum '#{clean_t}' is missing cases: #{missing.join(", ")}", node)
        end
        return
      end

      # 2. Bool exhaustiveness (`case flag; in true; in false`)
      if clean_t == "Bool"
        has_true = false
        has_false = false
        node.whens.each do |w|
          w.conds.each do |c|
            if c.is_a?(Crystal::BoolLiteral)
              c.value ? (has_true = true) : (has_false = true)
            elsif c.is_a?(Crystal::Path) && c.names.last == "Bool"
              return
            elsif c.is_a?(Crystal::Underscore)
              return
            end
          end
        end
        if !has_true || !has_false
          missing_b = [] of String
          missing_b << "true" unless has_true
          missing_b << "false" unless has_false
          compile_error("Exhaustive 'case ... in' for Bool is missing: #{missing_b.join(", ")}", node)
        end
        return
      end

      # 3. Nilable (`T?`) and Union (`A | B`) exhaustiveness
      variants = if clean_t.ends_with?("?")
                   [normalize_type_name(clean_t[0...-1]), "Nil"]
                 elsif clean_t.includes?("|")
                   clean_t.split("|").map { |p| normalize_type_name(p.strip) }.uniq
                 else
                   [] of String
                 end
      return if variants.size < 2

      covered_types = Set(String).new
      node.whens.each do |w|
        w.conds.each do |c|
          case c
          when Crystal::Underscore
            return
          when Crystal::NilLiteral
            covered_types << "Nil"
          when Crystal::Call
            if c.obj.is_a?(Crystal::ImplicitObj) && c.args.empty? && c.name == "nil?"
              covered_types << "Nil"
            end
          when Crystal::BoolLiteral
            covered_types << (c.value ? "Bool:true" : "Bool:false")
            if covered_types.includes?("Bool:true") && covered_types.includes?("Bool:false")
              covered_types << "Bool"
            end
          when Crystal::Path, Crystal::Generic, Crystal::Union
            t_list = c.is_a?(Crystal::Union) ? c.types.map(&.to_s) : [c.to_s]
            t_list.each do |raw_tn|
              nt = normalize_type_name(raw_tn)
              covered_types << nt
              covered_types << nt.split("::").last
              # Covering a superclass covers all its subclasses
              if base_c = (@classes[nt]? || @classes[nt.split("::").last]?)
                @classes.each_value do |sub_c|
                  if sub_c.ancestor_ids(@classes).includes?(base_c.class_id)
                    covered_types << sub_c.name
                  end
                end
              end
            end
          end
        end
      end

      missing_types = [] of String
      variants.each do |vt|
        short_v = vt.split("::").last
        next if covered_types.includes?(vt) || covered_types.includes?(short_v)
        # Check if `vt` is an abstract/base class whose concrete leaf subclasses are all covered
        if cls_v = (@classes[vt]? || @classes[short_v]?)
          concrete_subs = @classes.values.select { |sc| sc.class_id != cls_v.class_id && !sc.is_abstract && sc.ancestor_ids(@classes).includes?(cls_v.class_id) }
          if cls_v.is_abstract && !concrete_subs.empty? && concrete_subs.all? { |sc| covered_types.includes?(sc.name) }
            next
          end
        end
        missing_types << vt
      end

      unless missing_types.empty?
        compile_error("Exhaustive 'case ... in' for '#{cond_type}' is missing types: #{missing_types.join(", ")}", node)
      end
    end

    private def compile_case(
      node : Crystal::Case,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      dest = allocator.alloc_temp
      exit_jumps = [] of Int32

      if cond = node.cond
        cond_type = infer_expr_type(cond)
        validate_exhaustive_case(node, cond_type)
        is_int_nil_case = is_nilable_int_type?(cond_type)
        enum_map_case = cond_type ? (@enums[cond_type]? || @enums[cond_type.split("::").last]?) : nil
        cond_reg = compile_node(cond, allocator, instructions, fn)

        node.whens.each do |w|
          body_jump_patches = [] of Int32
          next_when_jump_patches = [] of Int32

          w.conds.each_with_index do |c, c_idx|
            is_last_cond = (c_idx == w.conds.size - 1)

            case c
            when Crystal::Underscore
              # Wildcard `in _` always matches!
              if !is_last_cond
                true_r = allocator.alloc_temp
                instructions << Instruction.encode_load_bool(true_r, true)
                j = instructions.size
                instructions << Instruction.encode_jump_if_true(true_r, 0_i16)
                body_jump_patches << j
                allocator.free_temp(true_r)
              end
            when Crystal::NilLiteral
              val_reg = allocator.alloc_temp
              if is_int_nil_case
                instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, val_reg, 0x8000_u16)
              else
                instructions << Instruction.encode_load_nil(val_reg)
              end
              eq_reg = allocator.alloc_temp
              instructions << Instruction.encode_cmp(CompareSubOp::Eq, eq_reg, cond_reg, val_reg)
              allocator.free_temp(val_reg)
              if is_last_cond
                j = instructions.size
                instructions << Instruction.encode_jump_if_false(eq_reg, 0_i16)
                next_when_jump_patches << j
              else
                j = instructions.size
                instructions << Instruction.encode_jump_if_true(eq_reg, 0_i16)
                body_jump_patches << j
              end
              allocator.free_temp(eq_reg)
            when Crystal::SymbolLiteral
              if enum_map_case && (matched_ev = enum_map_case.find { |(mk, _)| mk.downcase.gsub("_", "") == c.value.downcase.gsub("_", "") })
                val_reg = emit_int32_const_reg(matched_ev[1].to_i32, allocator, instructions)
              else
                val_reg = compile_node(c, allocator, instructions, fn)
              end
              eq_reg = allocator.alloc_temp
              instructions << Instruction.encode_cmp(CompareSubOp::Eq, eq_reg, cond_reg, val_reg)
              allocator.free_temp(val_reg)
              if is_last_cond
                j = instructions.size
                instructions << Instruction.encode_jump_if_false(eq_reg, 0_i16)
                next_when_jump_patches << j
              else
                j = instructions.size
                instructions << Instruction.encode_jump_if_true(eq_reg, 0_i16)
                body_jump_patches << j
              end
              allocator.free_temp(eq_reg)
            when Crystal::Call
              if c.obj.is_a?(Crystal::ImplicitObj)
                if enum_map_case && c.args.empty? && c.name.ends_with?("?") &&
                   (matched_ev = enum_map_case.find { |(mk, _)| mk.downcase.gsub("_", "") == c.name.rstrip('?').downcase.gsub("_", "") })
                  val_reg = emit_int32_const_reg(matched_ev[1].to_i32, allocator, instructions)
                  pred_reg = allocator.alloc_temp
                  instructions << Instruction.encode_cmp(CompareSubOp::Eq, pred_reg, cond_reg, val_reg)
                  allocator.free_temp(val_reg)
                else
                  imp_name = "__case_imp_#{@inline_counter}"
                  @inline_counter += 1
                  imp_local = allocator.allocate_local(imp_name)
                  instructions << Instruction.encode_abc(Opcode::Move, imp_local, cond_reg, 0_u8)
                  if ct = cond_type
                    @var_types[imp_name] = ct
                  end
                  rewritten_call = Crystal::Call.new(Crystal::Var.new(imp_name), c.name, c.args, block: c.block, named_args: c.named_args)
                  pred_reg = compile_node(rewritten_call, allocator, instructions, fn)
                end

                if is_last_cond
                  j = instructions.size
                  instructions << Instruction.encode_jump_if_false(pred_reg, 0_i16)
                  next_when_jump_patches << j
                else
                  j = instructions.size
                  instructions << Instruction.encode_jump_if_true(pred_reg, 0_i16)
                  body_jump_patches << j
                end
                allocator.free_temp(pred_reg)
              else
                val_reg = compile_node(c, allocator, instructions, fn)
                eq_reg = allocator.alloc_temp
                instructions << Instruction.encode_cmp(CompareSubOp::Eq, eq_reg, cond_reg, val_reg)
                allocator.free_temp(val_reg)

                if is_last_cond
                  j = instructions.size
                  instructions << Instruction.encode_jump_if_false(eq_reg, 0_i16)
                  next_when_jump_patches << j
                else
                  j = instructions.size
                  instructions << Instruction.encode_jump_if_true(eq_reg, 0_i16)
                  body_jump_patches << j
                end
                allocator.free_temp(eq_reg)
              end
            when Crystal::RangeLiteral
              from_reg = compile_node(c.from, allocator, instructions, fn)
              to_reg = compile_node(c.to, allocator, instructions, fn)

              ge_reg = allocator.alloc_temp
              instructions << Instruction.encode_cmp(CompareSubOp::Ge, ge_reg, cond_reg, from_reg)

              le_reg = allocator.alloc_temp
              if c.exclusive?
                instructions << Instruction.encode_cmp(CompareSubOp::Lt, le_reg, cond_reg, to_reg)
              else
                instructions << Instruction.encode_cmp(CompareSubOp::Le, le_reg, cond_reg, to_reg)
              end

              range_match = allocator.alloc_temp
              instructions << Instruction.encode_rrr(Opcode::Bitwise, BitwiseSubOp::And.value, range_match, ge_reg, le_reg)
              allocator.free_temp(from_reg)
              allocator.free_temp(to_reg)
              allocator.free_temp(ge_reg)
              allocator.free_temp(le_reg)

              if is_last_cond
                j = instructions.size
                instructions << Instruction.encode_jump_if_false(range_match, 0_i16)
                next_when_jump_patches << j
              else
                j = instructions.size
                instructions << Instruction.encode_jump_if_true(range_match, 0_i16)
                body_jump_patches << j
              end
              allocator.free_temp(range_match)
            when Crystal::Path, Crystal::Generic, Crystal::Union
              target_types = [] of String
              if c.is_a?(Crystal::Union)
                c.types.each { |t| target_types << t.to_s }
              else
                target_types << c.to_s
              end
              target_ids = [] of UInt32
              target_types.each do |tname|
                if tid = resolve_type_id(tname)
                  matching = @classes.values.select { |cl| cl.ancestor_ids(@classes).includes?(tid) }.map(&.class_id)
                  if matching.empty?
                    target_ids << tid
                  else
                    target_ids.concat(matching)
                  end
                end
              end
              target_ids.uniq!

              if target_ids.empty? && c.is_a?(Crystal::Path)
                # Enum member or constant path (e.g. `when Bus::Music`, `when Color::Red`, `when MAX_HP`) -> value equality!
                val_reg = compile_node(c, allocator, instructions, fn)
                eq_reg = allocator.alloc_temp
                instructions << Instruction.encode_cmp(CompareSubOp::Eq, eq_reg, cond_reg, val_reg)
                allocator.free_temp(val_reg)

                if is_last_cond
                  j = instructions.size
                  instructions << Instruction.encode_jump_if_false(eq_reg, 0_i16)
                  next_when_jump_patches << j
                else
                  j = instructions.size
                  instructions << Instruction.encode_jump_if_true(eq_reg, 0_i16)
                  body_jump_patches << j
                end
                allocator.free_temp(eq_reg)
              else
                type_match = allocator.alloc_temp
                if is_int_nil_case && target_ids.size == 1 && (target_ids[0] == TypeKind::Nil.value || target_ids[0] == TypeKind::Int32.value)
                  sent_r = allocator.alloc_temp
                  instructions << Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Upper16.value, sent_r, 0x8000_u16)
                  cmp_op = target_ids[0] == TypeKind::Nil.value ? CompareSubOp::Eq : CompareSubOp::Ne
                  instructions << Instruction.encode_cmp(cmp_op, type_match, cond_reg, sent_r)
                  allocator.free_temp(sent_r)
                elsif target_ids.empty?
                  instructions << Instruction.encode_load_bool(type_match, false)
                elsif target_ids.size == 1
                  tid_reg = allocator.alloc_temp
                  instructions << Instruction.encode_load_int(tid_reg, target_ids[0].to_u16)
                  seq_base = allocator.alloc_contiguous(2)
                  instructions << Instruction.encode_abc(Opcode::Move, seq_base, cond_reg, 0_u8)
                  instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, tid_reg, 0_u8)
                  instr_val = Instruction.call_native_raw(type_match, seq_base, NativeId::TypeIsA)
                  instructions << Instruction.new(instr_val)
                  allocator.free_temp(tid_reg)
                  allocator.free_temp(seq_base)
                  allocator.free_temp((seq_base + 1).to_u8)
                else
                  instructions << Instruction.encode_load_bool(type_match, false)
                  tid_jump_ends = [] of Int32
                  target_ids.each do |tid|
                    tid_reg = allocator.alloc_temp
                    instructions << Instruction.encode_load_int(tid_reg, tid.to_u16)
                    seq_base = allocator.alloc_contiguous(2)
                    instructions << Instruction.encode_abc(Opcode::Move, seq_base, cond_reg, 0_u8)
                    instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, tid_reg, 0_u8)
                    cur_check = allocator.alloc_temp
                    instr_val = Instruction.call_native_raw(cur_check, seq_base, NativeId::TypeIsA)
                    instructions << Instruction.new(instr_val)
                    allocator.free_temp(tid_reg)
                    allocator.free_temp(seq_base)
                    allocator.free_temp((seq_base + 1).to_u8)

                    j_next = instructions.size
                    instructions << Instruction.encode_jump_if_false(cur_check, 0_i16)
                    instructions << Instruction.encode_load_bool(type_match, true)
                    j_done = instructions.size
                    instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
                    tid_jump_ends << j_done
                    instructions[j_next] = Instruction.encode_jump_if_false(cur_check, (instructions.size - j_next - 1).to_i16)
                    allocator.free_temp(cur_check)
                  end
                  tid_end_pos = instructions.size
                  tid_jump_ends.each do |tje|
                    instructions[tje] = Instruction.encode_branch(Opcode::Jump, 0_u8, (tid_end_pos - tje - 1).to_i16)
                  end
                end

                if is_last_cond
                  j = instructions.size
                  instructions << Instruction.encode_jump_if_false(type_match, 0_i16)
                  next_when_jump_patches << j
                else
                  j = instructions.size
                  instructions << Instruction.encode_jump_if_true(type_match, 0_i16)
                  body_jump_patches << j
                end
                allocator.free_temp(type_match)
              end
            else
              val_reg = compile_node(c, allocator, instructions, fn)
              eq_reg = allocator.alloc_temp
              instructions << Instruction.encode_cmp(CompareSubOp::Eq, eq_reg, cond_reg, val_reg)
              allocator.free_temp(val_reg)

              if is_last_cond
                j = instructions.size
                instructions << Instruction.encode_jump_if_false(eq_reg, 0_i16)
                next_when_jump_patches << j
              else
                j = instructions.size
                instructions << Instruction.encode_jump_if_true(eq_reg, 0_i16)
                body_jump_patches << j
              end
              allocator.free_temp(eq_reg)
            end
          end

          cur_pos = instructions.size
          body_jump_patches.each do |bp|
            instructions[bp] = Instruction.encode_jump_if_true(instructions[bp].dst, (cur_pos - bp - 1).to_i16)
          end

          body_reg = compile_node(w.body, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, body_reg, 0_u8)
          allocator.free_temp(body_reg)

          j_exit = instructions.size
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
          exit_jumps << j_exit

          after_pos = instructions.size
          next_when_jump_patches.each do |np|
            instructions[np] = Instruction.encode_jump_if_false(instructions[np].dst, (after_pos - np - 1).to_i16)
          end
        end

        allocator.free_temp(cond_reg)
      else
        # Condition-less case
        node.whens.each do |w|
          body_jump_patches = [] of Int32
          next_when_jump_patches = [] of Int32

          w.conds.each_with_index do |c, c_idx|
            is_last = (c_idx == w.conds.size - 1)
            cond_res = compile_node(c, allocator, instructions, fn)
            if is_last
              j = instructions.size
              instructions << Instruction.encode_jump_if_false(cond_res, 0_i16)
              next_when_jump_patches << j
            else
              j = instructions.size
              instructions << Instruction.encode_jump_if_true(cond_res, 0_i16)
              body_jump_patches << j
            end
            allocator.free_temp(cond_res)
          end

          cur_pos = instructions.size
          body_jump_patches.each do |bp|
            instructions[bp] = Instruction.encode_jump_if_true(instructions[bp].dst, (cur_pos - bp - 1).to_i16)
          end

          body_reg = compile_node(w.body, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, body_reg, 0_u8)
          allocator.free_temp(body_reg)

          j_exit = instructions.size
          instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
          exit_jumps << j_exit

          after_pos = instructions.size
          next_when_jump_patches.each do |np|
            instructions[np] = Instruction.encode_jump_if_false(instructions[np].dst, (after_pos - np - 1).to_i16)
          end
        end
      end

      if el = node.else
        if !el.is_a?(Crystal::Nop)
          el_reg = compile_node(el, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, el_reg, 0_u8)
          allocator.free_temp(el_reg)
        else
          instructions << Instruction.encode_load_nil(dest)
        end
      else
        instructions << Instruction.encode_load_nil(dest)
      end

      end_pos = instructions.size
      exit_jumps.each do |ej|
        instructions[ej] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - ej - 1).to_i16)
      end

      dest
    end
  end
end
