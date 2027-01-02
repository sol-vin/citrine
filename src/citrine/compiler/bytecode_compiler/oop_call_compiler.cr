require "compiler/crystal/syntax"
require "./types"
require "../opcode"
require "../register_alloc"

module Citrine
  class BytecodeCompiler
    # Resolves the most specific overloaded function key in `@function_indices` for `base_name`
    # matching all inferred argument types (`$arity$T0_T1_...`), partial `Any` wildcards, `$arity$T0`, `$arity`, or `base_name`.
    private def resolve_overloaded_callee(
      base_name : String,
      call_args : Array(Crystal::ASTNode),
      named_count : Int32 = 0,
      has_captured_block : Bool = false,
    ) : String?
      if has_captured_block
        if blk_match = resolve_overloaded_callee_with_tags(
             base_name,
             call_args.map { |a| overload_param_tag(infer_expr_type(a)) } + ["Proc"],
             call_args.size + named_count + 1,
             call_args.size + 1,
             allow_base_fallback: false
           )
          return blk_match
        end
      end
      resolve_overloaded_callee_with_tags(
        base_name,
        call_args.map { |a| overload_param_tag(infer_expr_type(a)) },
        call_args.size + named_count,
        call_args.size,
        allow_base_fallback: true
      )
    end

    private def resolve_overloaded_callee_with_tags(
      base_name : String,
      arg_tags : Array(String),
      supplied_arity : Int32,
      positional_count : Int32,
      allow_base_fallback : Bool = true,
    ) : String?
      if supplied_arity > 0 && positional_count == supplied_arity
        exact_key = "#{base_name}$#{supplied_arity}$#{arg_tags.join("_")}"
        return exact_key if @function_indices.has_key?(exact_key)

        # Match partial wildcard overloads (e.g., `def f(x : Int32, y)` -> `$2$Int32_Any`)
        prefix = "#{base_name}$#{supplied_arity}$"
        best_key : String? = nil
        best_score = -1
        @function_indices.each_key do |k|
          next unless k.starts_with?(prefix)
          suffix = k[prefix.size..-1]
          parts = suffix.split("_")
          next unless parts.size == supplied_arity
          score = 0
          ok = true
          parts.each_with_index do |pt, idx|
            at = arg_tags[idx]
            if pt == "Any"
              score += 1
            elsif pt == at
              score += 4
            elsif at == "Any"
              score += 1
            else
              ok = false
              break
            end
          end
          if ok && score > best_score
            best_score = score
            best_key = k
          end
        end
        return best_key if best_key

        if arg_tags[0] != "Any"
          t0_key = "#{base_name}$#{supplied_arity}$#{arg_tags[0]}"
          return t0_key if @function_indices.has_key?(t0_key)
        end
      end

      arity_key = "#{base_name}$#{supplied_arity}"
      return arity_key if @function_indices.has_key?(arity_key)
      return base_name if allow_base_fallback && @function_indices.has_key?(base_name)
      nil
    end

    private def compile_oop_call(
      node : Crystal::Call,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
      dest : UInt8,
      obj_str : String,
    ) : UInt8?
      # Exception raising: raise / raise("msg") / raise(CustomError.new("msg"))
      if node.name == "raise" && (node.obj.nil? || obj_str == "Citrine")
        exc_reg = if node.args.empty?
                    er = allocator.alloc_temp
                    instructions << Instruction.new(Instruction.call_native_raw(er, 0_u8, NativeId::ExcGetCurrent))
                    er
                  else
                    arg0 = node.args[0]
                    arg0_t = infer_expr_type(arg0)
                    if is_string_type?(arg0_t) && @classes.has_key?("Exception")
                      exc_new = Crystal::Call.new(Crystal::Path.new(["Exception"]), "new", [arg0])
                      compile_node(exc_new, allocator, instructions, fn)
                    else
                      compile_node(arg0, allocator, instructions, fn)
                    end
                  end
        instructions << Instruction.new(Instruction.call_native_raw(dest, exc_reg, NativeId::ExcRaise))
        allocator.free_temp(exc_reg)
        instructions << Instruction.encode_load_nil(dest)
        return dest
      end

      # First-class Proc#call and Proc#arity
      if node.name == "call" && node.obj && !user_type_defines_method?(node.obj, "call")
        proc_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        arg_regs = node.args.map { |a| compile_node(a, allocator, instructions, fn) }
        seq_base = allocator.alloc_contiguous(arg_regs.size + 2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, proc_reg, 0_u8)
        instructions << Instruction.encode_load_int((seq_base + 1).to_u8, arg_regs.size.to_u16)
        arg_regs.each_with_index do |ar, i|
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 2 + i).to_u8, ar, 0_u8)
        end
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_base, NativeId::ProcCall))
        allocator.free_temp(proc_reg)
        arg_regs.each { |ar| allocator.free_temp(ar) }
        (arg_regs.size + 2).times { |i| allocator.free_temp((seq_base + i).to_u8) }
        return dest
      end

      if node.name == "arity" && node.obj && node.args.empty? && !user_type_defines_method?(node.obj, "arity")
        proc_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
        seq_b = allocator.alloc_contiguous(2)
        instructions << Instruction.encode_abc(Opcode::Move, seq_b, proc_reg, 0_u8)
        instructions << Instruction.encode_load_int((seq_b + 1).to_u8, 1_u16)
        instructions << Instruction.new(Instruction.call_native_raw(dest, seq_b, NativeId::ObjectGetField))
        allocator.free_temp(proc_reg)
        allocator.free_temp(seq_b)
        allocator.free_temp((seq_b + 1).to_u8)
        return dest
      end

      # Resolve generic type / generic module / type-alias receiver for constructors, static factory methods, and class properties
      if node.obj.is_a?(Crystal::Generic)
        g_node = node.obj.as(Crystal::Generic)
        g_base = g_node.name.to_s.gsub(/^::/, "")
        t_args = g_node.type_vars.map(&.to_s)
        if generic_template_exists?(g_base)
          obj_str = ensure_generic_instantiated(g_base, t_args)
        elsif generic_module_exists?(g_base)
          obj_str = ensure_generic_module_instantiated(g_base, t_args)
        end
      elsif is_type_or_module_receiver_node?(node.obj) && !obj_str.empty? && (prog = @program) && prog.type_aliases.has_key?(obj_str)
        norm_alias = normalize_type_name(obj_str)
        obj_str = norm_alias if @classes.has_key?(norm_alias) || @modules.has_key?(norm_alias)
      end

      eff_obj_str = obj_str
      if node.name == "new" && is_type_or_module_receiver_node?(node.obj)
        if !@classes.has_key?(eff_obj_str) && generic_template_exists?(eff_obj_str) && (prog = @program)
          if tmpl = (prog.generic_structs[eff_obj_str]? || prog.generic_structs[eff_obj_str.split("::").last]?)
            inferred_targs = infer_generic_ctor_type_args(tmpl, node.args, node.named_args)
            eff_obj_str = ensure_generic_instantiated(eff_obj_str, inferred_targs)
          end
        else
          norm_o = normalize_type_name(eff_obj_str)
          eff_obj_str = norm_o if @classes.has_key?(norm_o)
        end
      end

      # Class instantiation: Foo.new(...)
      if @classes.has_key?(eff_obj_str) && node.name == "new"
        obj_str = eff_obj_str
        cls_info = @classes[obj_str]
        if cls_info.is_abstract
          panic_str = "Cannot instantiate abstract class #{obj_str}"
          s_idx = add_string(panic_str)
          c_idx = add_constant(ConstValue.new(ConstType::String, int_val: s_idx, str_val: panic_str))
          p_reg = allocator.alloc_temp
          instructions << Instruction.encode_ab_imm(Opcode::LoadConst, p_reg, c_idx.to_u16)
          instr_val = Instruction.call_native_raw(dest, p_reg, NativeId::Panic)
          instructions << Instruction.new(instr_val)
          allocator.free_temp(p_reg)
          return dest
        end
        fin_idx : Int32? = nil
        fin_cls : String? = cls_info.name
        seen_fin = Set(String).new
        while fin_cls && !seen_fin.includes?(fin_cls)
          seen_fin << fin_cls
          if fidx = @function_indices["#{fin_cls}#finalize"]?
            fin_idx = fidx
            break
          end
          fin_cls = @classes[fin_cls]?.try(&.superclass_name)
        end

        cid_reg = allocator.alloc_temp
        cnt_reg = allocator.alloc_temp
        is_struct_reg = allocator.alloc_temp
        if fin_idx && !cls_info.is_struct
          add_string("citrine:fin:#{cls_info.class_id}:#{fin_idx}")
          flagged_cid = cls_info.class_id | 0x40000000_u32
          c_idx = add_constant(ConstValue.new(ConstType::Int32, int_val: flagged_cid.to_i32!, uint_val: flagged_cid))
          instructions << Instruction.encode_ab_imm(Opcode::LoadConst, cid_reg, c_idx.to_u16)
        else
          instructions << Instruction.encode_load_int(cid_reg, cls_info.class_id.to_u16)
        end
        f_count = cls_info.fields.size > 0 ? cls_info.fields.size : 1
        instructions << Instruction.encode_load_int(cnt_reg, f_count.to_u16)
        instructions << Instruction.encode_load_int(is_struct_reg, cls_info.is_struct ? 1_u16 : 0_u16)
        seq_base = allocator.alloc_contiguous(3)
        instructions << Instruction.encode_abc(Opcode::Move, seq_base, cid_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, cnt_reg, 0_u8)
        instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 2).to_u8, is_struct_reg, 0_u8)
        obj_val = Instruction.call_native_raw(dest, seq_base, NativeId::ObjectNew)
        instructions << Instruction.new(obj_val)
        allocator.free_temp(cid_reg)
        allocator.free_temp(cnt_reg)
        allocator.free_temp(is_struct_reg)
        3.times { |i| allocator.free_temp((seq_base + i).to_u8) }

        # Apply default property/field initializers (`property hp : Int32 = 100`) before `initialize` runs!
        cls_info.field_defaults.each do |fname, def_expr|
          f_idx = cls_info.field_index(fname)
          dv_reg = compile_node(def_expr, allocator, instructions, fn)
          seq_d = allocator.alloc_contiguous(3)
          instructions << Instruction.encode_abc(Opcode::Move, seq_d, dest, 0_u8)
          instructions << Instruction.encode_load_int((seq_d + 1).to_u8, f_idx.to_u16)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_d + 2).to_u8, dv_reg, 0_u8)
          dummy_d = allocator.alloc_temp
          instructions << Instruction.new(Instruction.call_native_raw(dummy_d, seq_d, NativeId::ObjectSetField))
          allocator.free_temp(dv_reg)
          allocator.free_temp(dummy_d)
          3.times { |i| allocator.free_temp((seq_d + i).to_u8) }
        end

        # Call initialize if present (walking superclass hierarchy when subclass inherits initialize!)
        named_cnt = node.named_args.try(&.size) || 0
        init_name : String? = nil
        walk_init_cls : String? = obj_str
        seen_init = Set(String).new
        has_blk_init = !node.block.nil? || !node.block_arg.nil?
        while walk_init_cls && !seen_init.includes?(walk_init_cls)
          seen_init << walk_init_cls
          if found_init = resolve_overloaded_callee("#{walk_init_cls}#initialize", node.args, named_cnt, has_blk_init)
            init_name = found_init
            break
          end
          walk_init_cls = @classes[walk_init_cls]?.try(&.superclass_name)
        end
        if init_name && (init_idx = @function_indices[init_name]?)
          effective_init_args = bind_call_arguments(node, @program_defs[init_name]?)
          call_base = allocator.alloc_call_frame(effective_init_args.size + 2)
          instructions << Instruction.encode_abc(Opcode::Move, (call_base + 1).to_u8, dest, 0_u8)
          effective_init_args.each_with_index do |arg, i|
            arg_reg = compile_node(arg, allocator, instructions, fn)
            target_reg = (call_base + 2_u8 + i.to_u8).to_u8
            instructions << Instruction.encode_abc(Opcode::Move, target_reg, arg_reg, 0_u8)
            allocator.free_temp(arg_reg)
          end
          dummy_dest = call_base
          instructions << Instruction.encode_ab_imm(Opcode::Call, dummy_dest, init_idx.to_u16)
          (effective_init_args.size + 1).times { |i| allocator.free_temp((call_base + 1_u8 + i.to_u8).to_u8) }
          allocator.free_temp(dummy_dest)
        end
        return dest
      end

      # Yield / with self yield block inlining (supports both literal `do ... end` blocks and `&proc` forwarding!)
      eff_inline_block = node.block
      if eff_inline_block.nil? && (ba_inl = node.block_arg)
        if ba_inl.is_a?(Crystal::Var)
          eff_inline_block = Crystal::Block.new(
            [Crystal::Var.new("__ba0")],
            Crystal::Call.new(Crystal::Var.new(ba_inl.name), "call", [Crystal::Var.new("__ba0").as(Crystal::ASTNode)])
          )
        end
      end
      if block = eff_inline_block
        block_target_name : String? = nil
        recv_t_for_blk = node.obj ? infer_expr_type(node.obj) : nil
        if node.obj
          if recv_t = recv_t_for_blk
            curr_c : String? = recv_t.split("(").first.strip
            seen_c = Set(String).new
            while curr_c && !seen_c.includes?(curr_c)
              seen_c << curr_c
              short_c = curr_c.split("::").last
              [curr_c, short_c].each do |cn|
                cand = "#{cn}##{node.name}"
                if @program_defs.has_key?(cand)
                  block_target_name = cand
                  break
                end
              end
              break if block_target_name
              curr_c = (@classes[curr_c]? || @classes[short_c]?).try(&.superclass_name)
            end
          end
          if block_target_name.nil? && !obj_str.empty?
            cands = [
              "#{obj_str}.#{node.name}",
              "#{obj_str}::#{node.name}",
              "#{obj_str}##{node.name}",
              "Citrine::#{obj_str}.#{node.name}",
              "Citrine::#{obj_str}::#{node.name}",
            ]
            if ns = @current_namespace
              cands << "#{ns}::#{obj_str}.#{node.name}"
              cands << "#{ns}::#{obj_str}::#{node.name}"
            end
            cands.each do |cand|
              if @program_defs.has_key?(cand)
                block_target_name = cand
                break
              end
            end
          end
          if block_target_name.nil? && !obj_str.empty? && !is_builtin_non_class_type?(recv_t_for_blk)
            @classes.each_key do |cname|
              cand = "#{cname}##{node.name}"
              if @program_defs.has_key?(cand)
                block_target_name = cand
                break
              end
            end
          end
        elsif cur_cls = @current_class
          curr_c = cur_cls.name
          seen_c = Set(String).new
          while curr_c && !seen_c.includes?(curr_c)
            seen_c << curr_c
            cand = "#{curr_c}##{node.name}"
            if @program_defs.has_key?(cand)
              block_target_name = cand
              break
            end
            curr_c = @classes[curr_c]?.try(&.superclass_name)
          end
        end
        if block_target_name.nil? && node.obj.nil? && (ns = @current_namespace)
          parts = ns.split("::")
          parts.size.times do |i|
            cand_prefix = parts[0..(parts.size - 1 - i)].join("::")
            [".", "::"].each do |sep|
              cand_name = "#{cand_prefix}#{sep}#{node.name}"
              if @program_defs.has_key?(cand_name)
                block_target_name = cand_name
                break
              end
            end
            break if block_target_name
          end
        end
        block_target_name ||= node.name if @program_defs.has_key?(node.name)

        if block_target_name && (def_node = @program_defs[block_target_name]?)
          if (fvs_b = def_node.free_vars) && !fvs_b.empty?
            if spec_bk = specialize_forall_method_if_needed(block_target_name, def_node, node)
              def_node = @program_defs[spec_bk]? || def_node
            end
          end
          if has_yield_node?(def_node.body)
            return inline_block_call(node, def_node, block, allocator, instructions, fn)
          end
        end
      end

      # Super call: super / super(args...)
      if node.name == "super"
        cls = @current_class
        unless cls && (sc_name = cls.superclass_name)
          compile_error("Cannot call super outside of a subclass method", node)
        end
        m_name = @current_method_name || compile_error("super called outside of a method", node)

        # Look up method in ancestor classes
        super_f_idx : Int32? = nil
        curr_sc : String? = sc_name
        seen_sc = Set(String).new
        while curr_sc && !seen_sc.includes?(curr_sc)
          seen_sc << curr_sc
          cand = "#{curr_sc}##{m_name}"
          if idx = @function_indices[cand]?
            super_f_idx = idx
            break
          end
          curr_sc = @classes[curr_sc]?.try(&.superclass_name)
        end

        unless super_f_idx
          compile_error("super: method '#{m_name}' not found in any superclass of #{cls.name}", node)
        end

        self_reg = @current_self_reg || allocator.get_local("self") || 0_u8
        super_args = if node.args.empty? && !node.has_parentheses?
                       @current_method_arg_names.map { |an| Crystal::Var.new(an).as(Crystal::ASTNode) }
                     else
                       node.args
                     end

        call_base = allocator.alloc_call_frame(super_args.size + 2)
        instructions << Instruction.encode_abc(Opcode::Move, (call_base + 1).to_u8, self_reg, 0_u8)

        super_args.each_with_index do |arg, i|
          arg_reg = compile_node(arg, allocator, instructions, fn)
          target_reg = (call_base + 2_u8 + i.to_u8).to_u8
          instructions << Instruction.encode_abc(Opcode::Move, target_reg, arg_reg, 0_u8)
          allocator.free_temp(arg_reg)
        end

        dest_call = call_base
        instructions << Instruction.encode_ab_imm(Opcode::Call, dest_call, super_f_idx.to_u16)
        (super_args.size + 1).times { |i| allocator.free_temp((dest_call + 1_u8 + i.to_u8).to_u8) }
        instructions << Instruction.encode_abc(Opcode::Move, dest, dest_call, 0_u8)
        allocator.free_temp(dest_call)
        return dest
      end

      # Instance method call: obj.method(args...) with polymorphic subclass dispatch
      if node.obj && !node.obj.is_a?(Crystal::Path) && !node.obj.is_a?(Crystal::Generic) && !(node.obj.is_a?(Crystal::Self) && @current_class.nil? && @current_self_reg.nil?)
        recv_type = infer_expr_type(node.obj)

        matched_method : String? = nil
        base_cls_info : ClassInfo? = nil
        is_enum_recv = false
        exp_args_probe = node.args.any?(&.is_a?(Crystal::Splat)) ? expand_splat_args(node.args) : node.args
        named_cnt_probe = node.named_args.try(&.size) || 0
        has_blk_probe = !node.block.nil? || !node.block_arg.nil?
        if clean_rt = strip_nilable_type(recv_type)
          clean_recv = clean_rt.split("(").first.strip
          clean_recv = clean_recv[2..-1] if clean_recv.starts_with?("::")
          is_enum_recv = @enums.has_key?(clean_recv) || @enums.has_key?(clean_recv.split("::").last)
          base_cls_info = resolve_class_info(clean_recv)
          curr_cls : String? = base_cls_info ? base_cls_info.name : clean_recv
          seen_cls = Set(String).new
          while curr_cls && !seen_cls.includes?(curr_cls)
            seen_cls << curr_cls
            if found_m = (find_and_specialize_forall_callee("#{curr_cls}##{node.name}", node) ||
                          resolve_overloaded_callee("#{curr_cls}##{node.name}", exp_args_probe, named_cnt_probe, has_blk_probe))
              matched_method = found_m
              break
            end
            curr_cls = resolve_class_info(curr_cls).try(&.superclass_name)
          end
          if matched_method.nil? && is_enum_recv
            short_enum = clean_recv.split("::").last
            matched_method = find_and_specialize_forall_callee("#{short_enum}##{node.name}", node) ||
                             resolve_overloaded_callee("#{short_enum}##{node.name}", exp_args_probe, named_cnt_probe, has_blk_probe)
          end
        end

        # Collect overriding subclass candidates (most-derived first) for polymorphic virtual dispatch
        poly_candidates = [] of Tuple(UInt32, Int32)
        if base_cls_info
          subclasses = @classes.values.select do |c|
            c.class_id != base_cls_info.class_id && c.ancestor_ids(@classes).includes?(base_cls_info.class_id)
          end
          subclasses.sort_by! { |c| -c.ancestor_ids(@classes).size }
          subclasses.each do |sub_c|
            if (sub_key = resolve_overloaded_callee("#{sub_c.name}##{node.name}", exp_args_probe, named_cnt_probe, has_blk_probe)) && (sub_f_idx = @function_indices[sub_key]?)
              poly_candidates << {sub_c.class_id, sub_f_idx} if sub_key != matched_method
            end
          end
        elsif matched_method.nil? && !is_enum_recv && !is_builtin_non_class_type?(recv_type) && @instance_method_names.includes?(node.name)
          # Untyped receiver (e.g. element from heterogeneous Array): check all classes implementing #method
          impl_classes = @classes.values.select { |c| @function_indices.has_key?("#{c.name}##{node.name}") }
          impl_classes.sort_by! { |c| -c.ancestor_ids(@classes).size }
          if impl_classes.size == 1
            matched_method = "#{impl_classes[0].name}##{node.name}"
          elsif impl_classes.size > 1
            matched_method = "#{impl_classes.last.name}##{node.name}"
            impl_classes[0...-1].each do |ic|
              if ic_idx = @function_indices["#{ic.name}##{node.name}"]?
                poly_candidates << {ic.class_id, ic_idx}
              end
            end
          end
        end

        if matched_method && (f_idx = @function_indices[matched_method]?)
          effective_args = bind_call_arguments(node, @program_defs[matched_method]?)

          obj_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          arg_regs = effective_args.map { |arg| compile_node(arg, allocator, instructions, fn) }

          if poly_candidates.empty?
            call_base = allocator.alloc_call_frame(arg_regs.size + 2)
            dest_call = call_base
            instructions << Instruction.encode_abc(Opcode::Move, (dest_call + 1).to_u8, obj_reg, 0_u8)
            arg_regs.each_with_index do |ar, i|
              instructions << Instruction.encode_abc(Opcode::Move, (dest_call + 2 + i).to_u8, ar, 0_u8)
            end
            instructions << Instruction.encode_ab_imm(Opcode::Call, dest_call, f_idx.to_u16)
            (arg_regs.size + 1).times { |i| allocator.free_temp((dest_call + 1 + i).to_u8) }
            instructions << Instruction.encode_abc(Opcode::Move, dest, dest_call, 0_u8)
            allocator.free_temp(dest_call)
          else
            end_jumps = [] of Int32
            poly_candidates.each do |(sub_cid, sub_f_idx)|
              tid_reg = allocator.alloc_temp
              instructions << Instruction.encode_load_int(tid_reg, sub_cid.to_u16)
              seq_base = allocator.alloc_contiguous(2)
              instructions << Instruction.encode_abc(Opcode::Move, seq_base, obj_reg, 0_u8)
              instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, tid_reg, 0_u8)
              chk_reg = allocator.alloc_temp
              instructions << Instruction.new(Instruction.call_native_raw(chk_reg, seq_base, NativeId::TypeIsA))
              allocator.free_temp(tid_reg)
              allocator.free_temp(seq_base)
              allocator.free_temp((seq_base + 1).to_u8)

              skip_idx = instructions.size
              instructions << Instruction.encode_jump_if_false(chk_reg, 0_i16)
              allocator.free_temp(chk_reg)

              call_base = allocator.alloc_call_frame(arg_regs.size + 2)
              dest_call = call_base
              instructions << Instruction.encode_abc(Opcode::Move, (dest_call + 1).to_u8, obj_reg, 0_u8)
              arg_regs.each_with_index do |ar, i|
                instructions << Instruction.encode_abc(Opcode::Move, (dest_call + 2 + i).to_u8, ar, 0_u8)
              end
              instructions << Instruction.encode_ab_imm(Opcode::Call, dest_call, sub_f_idx.to_u16)
              (arg_regs.size + 1).times { |i| allocator.free_temp((dest_call + 1 + i).to_u8) }
              instructions << Instruction.encode_abc(Opcode::Move, dest, dest_call, 0_u8)
              allocator.free_temp(dest_call)

              end_jumps << instructions.size
              instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
              instructions[skip_idx] = Instruction.encode_jump_if_false(chk_reg, (instructions.size - skip_idx - 1).to_i16)
            end

            # Fallback to base implementation
            call_base = allocator.alloc_call_frame(arg_regs.size + 2)
            dest_call = call_base
            instructions << Instruction.encode_abc(Opcode::Move, (dest_call + 1).to_u8, obj_reg, 0_u8)
            arg_regs.each_with_index do |ar, i|
              instructions << Instruction.encode_abc(Opcode::Move, (dest_call + 2 + i).to_u8, ar, 0_u8)
            end
            instructions << Instruction.encode_ab_imm(Opcode::Call, dest_call, f_idx.to_u16)
            (arg_regs.size + 1).times { |i| allocator.free_temp((dest_call + 1 + i).to_u8) }
            instructions << Instruction.encode_abc(Opcode::Move, dest, dest_call, 0_u8)
            allocator.free_temp(dest_call)

            end_pos = instructions.size
            end_jumps.each do |ej|
              instructions[ej] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - ej - 1).to_i16)
            end
          end

          allocator.free_temp(obj_reg)
          arg_regs.each { |ar| allocator.free_temp(ar) }
          return dest
        elsif base_cls_info && (mm = base_cls_info.method_missing_macro)
          obj_reg = compile_node(node.obj.not_nil!, allocator, instructions, fn)
          @inline_counter += 1
          mm_uid = @inline_counter
          mm_arg_vars = [] of Crystal::ASTNode
          node.args.each_with_index do |marg, m_i|
            tmp_m = "__mm_arg_#{mm_uid}_#{m_i}"
            t_reg = allocator.allocate_local(tmp_m)
            if mt = infer_expr_type(marg)
              @var_types[tmp_m] = mt
            end
            ar_reg = compile_node(marg, allocator, instructions, fn)
            instructions << Instruction.encode_abc(Opcode::Move, t_reg, ar_reg, 0_u8)
            allocator.free_temp(ar_reg)
            mm_arg_vars << Crystal::Var.new(tmp_m)
          end
          hygienic_call = Crystal::Call.new(nil, node.name, mm_arg_vars, node.block, node.block_arg, node.named_args)
          expanded_mm = MacroExpander.expand_method_missing_ast(mm, hygienic_call, @filename, allocator.local_map.keys)
          old_s_mm = @current_self_reg
          old_c_mm = @current_class
          @current_self_reg = obj_reg
          @current_class = base_cls_info
          mm_res = compile_node(expanded_mm, allocator, instructions, fn)
          @current_self_reg = old_s_mm
          @current_class = old_c_mm
          instructions << Instruction.encode_abc(Opcode::Move, dest, mm_res, 0_u8)
          allocator.free_temp(mm_res)
          allocator.free_temp(obj_reg)
          return dest
        end
      end

      # Class property getter / setter access
      clean_prop_name = node.name.ends_with?("=") ? node.name[0...-1] : node.name
      prop_cls = obj_str
      prop_offset : Int32? = nil
      while !prop_cls.empty?
        if off = @class_prop_offsets["#{prop_cls}::#{clean_prop_name}"]?
          prop_offset = off
          break
        end
        prop_cls = @classes[prop_cls]?.try(&.superclass_name) || ""
      end

      if prop_offset
        addr_val = @class_prop_base + (prop_offset.to_u32 * 4)
        if node.name.ends_with?("=") && node.args.size == 1
          val_reg = compile_node(node.args[0], allocator, instructions, fn)
          addr_reg = allocator.alloc_temp
          idx_reg = allocator.alloc_temp
          instructions << Instruction.encode_load_int(idx_reg, 0_u16)
          c_idx = add_constant(ConstValue.new(ConstType::Int32, int_val: addr_val.to_i32))
          instructions << Instruction.encode_ab_imm(Opcode::LoadConst, addr_reg, c_idx.to_u16)
          seq_base = allocator.alloc_contiguous(3)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, addr_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, idx_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 2).to_u8, val_reg, 0_u8)
          instr_val = Instruction.call_native_raw(dest, seq_base, NativeId::PointerSet)
          instructions << Instruction.new(instr_val)
          allocator.free_temp(addr_reg)
          allocator.free_temp(idx_reg)
          allocator.free_temp(val_reg)
          3.times { |i| allocator.free_temp((seq_base + i).to_u8) }
          return dest
        elsif node.args.empty?
          addr_reg = allocator.alloc_temp
          idx_reg = allocator.alloc_temp
          instructions << Instruction.encode_load_int(idx_reg, 0_u16)
          c_idx = add_constant(ConstValue.new(ConstType::Int32, int_val: addr_val.to_i32))
          instructions << Instruction.encode_ab_imm(Opcode::LoadConst, addr_reg, c_idx.to_u16)
          seq_base = allocator.alloc_contiguous(2)
          instructions << Instruction.encode_abc(Opcode::Move, seq_base, addr_reg, 0_u8)
          instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, idx_reg, 0_u8)
          instr_val = Instruction.call_native_raw(dest, seq_base, NativeId::PointerGet)
          instructions << Instruction.new(instr_val)
          allocator.free_temp(addr_reg)
          allocator.free_temp(idx_reg)
          allocator.free_temp(seq_base)
          allocator.free_temp((seq_base + 1).to_u8)
          return dest
        end
      end

      # Implicit self instance method call inside an enum method (`enum Foo; def bar; helper(...); end; end`)
      if node.obj.nil? && @current_class.nil? && (enum_self_reg = @current_self_reg) && (enum_ns = @current_namespace) &&
         (@enums.has_key?(enum_ns) || @enums.has_key?(enum_ns.split("::").last))
        exp_enum_probe = node.args.any?(&.is_a?(Crystal::Splat)) ? expand_splat_args(node.args) : node.args
        named_enum_cnt = node.named_args.try(&.size) || 0
        has_blk_enum = !node.block.nil? || !node.block_arg.nil?
        matched_enum_m = resolve_overloaded_callee("#{enum_ns}##{node.name}", exp_enum_probe, named_enum_cnt, has_blk_enum) ||
                         resolve_overloaded_callee("#{enum_ns.split("::").last}##{node.name}", exp_enum_probe, named_enum_cnt, has_blk_enum)
        if matched_enum_m && (ef_idx = @function_indices[matched_enum_m]?)
          eff_e_args = bind_call_arguments(node, @program_defs[matched_enum_m]?)
          e_arg_regs = eff_e_args.map { |arg| compile_node(arg, allocator, instructions, fn) }
          call_base = allocator.alloc_call_frame(e_arg_regs.size + 2)
          instructions << Instruction.encode_abc(Opcode::Move, (call_base + 1).to_u8, enum_self_reg, 0_u8)
          e_arg_regs.each_with_index do |ar, i|
            instructions << Instruction.encode_abc(Opcode::Move, (call_base + 2 + i).to_u8, ar, 0_u8)
          end
          instructions << Instruction.encode_ab_imm(Opcode::Call, call_base, ef_idx.to_u16)
          (e_arg_regs.size + 1).times { |i| allocator.free_temp((call_base + 1 + i).to_u8) }
          instructions << Instruction.encode_abc(Opcode::Move, dest, call_base, 0_u8)
          allocator.free_temp(call_base)
          e_arg_regs.each { |ar| allocator.free_temp(ar) }
          return dest
        end
      end

      # Implicit self instance method call: func(args...) within a class instance method (with virtual dispatch!)
      if node.obj.nil? && (cls = @current_class) && (self_reg = @current_self_reg)
        self_cls : String? = cls.name
        matched_self_method : String? = nil
        exp_self_probe = node.args.any?(&.is_a?(Crystal::Splat)) ? expand_splat_args(node.args) : node.args
        named_self_cnt = node.named_args.try(&.size) || 0
        has_blk_self = !node.block.nil? || !node.block_arg.nil?
        seen_self = Set(String).new
        while self_cls && !seen_self.includes?(self_cls)
          seen_self << self_cls
          if found_sm = (find_and_specialize_forall_callee("#{self_cls}##{node.name}", node) ||
                         resolve_overloaded_callee("#{self_cls}##{node.name}", exp_self_probe, named_self_cnt, has_blk_self))
            matched_self_method = found_sm
            break
          end
          self_cls = @classes[self_cls]?.try(&.superclass_name)
        end

        if matched_self_method && (f_idx = @function_indices[matched_self_method]?)
          effective_self_args = bind_call_arguments(node, @program_defs[matched_self_method]?)
          arg_regs = effective_self_args.map { |arg| compile_node(arg, allocator, instructions, fn) }

          # Check if subclasses of `cls` override `node.name` for polymorphic virtual dispatch on `self`
          self_poly = [] of Tuple(UInt32, Int32)
          subclasses = @classes.values.select do |c|
            c.class_id != cls.class_id && c.ancestor_ids(@classes).includes?(cls.class_id)
          end
          subclasses.sort_by! { |c| -c.ancestor_ids(@classes).size }
          subclasses.each do |sub_c|
            if (sub_key = resolve_overloaded_callee("#{sub_c.name}##{node.name}", exp_self_probe, named_self_cnt, has_blk_self)) && (sub_f_idx = @function_indices[sub_key]?)
              self_poly << {sub_c.class_id, sub_f_idx} if sub_f_idx != f_idx
            end
          end

          if self_poly.empty?
            call_base = allocator.alloc_call_frame(arg_regs.size + 2)
            dest_call = call_base
            instructions << Instruction.encode_abc(Opcode::Move, (dest_call + 1).to_u8, self_reg, 0_u8)
            arg_regs.each_with_index do |ar, i|
              instructions << Instruction.encode_abc(Opcode::Move, (dest_call + 2 + i).to_u8, ar, 0_u8)
            end
            instructions << Instruction.encode_ab_imm(Opcode::Call, dest_call, f_idx.to_u16)
            (arg_regs.size + 1).times { |i| allocator.free_temp((dest_call + 1 + i).to_u8) }
            instructions << Instruction.encode_abc(Opcode::Move, dest, dest_call, 0_u8)
            allocator.free_temp(dest_call)
          else
            end_jumps = [] of Int32
            self_poly.each do |(sub_cid, sub_f_idx)|
              tid_reg = allocator.alloc_temp
              instructions << Instruction.encode_load_int(tid_reg, sub_cid.to_u16)
              seq_base = allocator.alloc_contiguous(2)
              instructions << Instruction.encode_abc(Opcode::Move, seq_base, self_reg, 0_u8)
              instructions << Instruction.encode_abc(Opcode::Move, (seq_base + 1).to_u8, tid_reg, 0_u8)
              chk_reg = allocator.alloc_temp
              instructions << Instruction.new(Instruction.call_native_raw(chk_reg, seq_base, NativeId::TypeIsA))
              allocator.free_temp(tid_reg)
              allocator.free_temp(seq_base)
              allocator.free_temp((seq_base + 1).to_u8)

              skip_idx = instructions.size
              instructions << Instruction.encode_jump_if_false(chk_reg, 0_i16)
              allocator.free_temp(chk_reg)

              call_base = allocator.alloc_call_frame(arg_regs.size + 2)
              dest_call = call_base
              instructions << Instruction.encode_abc(Opcode::Move, (dest_call + 1).to_u8, self_reg, 0_u8)
              arg_regs.each_with_index do |ar, i|
                instructions << Instruction.encode_abc(Opcode::Move, (dest_call + 2 + i).to_u8, ar, 0_u8)
              end
              instructions << Instruction.encode_ab_imm(Opcode::Call, dest_call, sub_f_idx.to_u16)
              (arg_regs.size + 1).times { |i| allocator.free_temp((dest_call + 1 + i).to_u8) }
              instructions << Instruction.encode_abc(Opcode::Move, dest, dest_call, 0_u8)
              allocator.free_temp(dest_call)

              end_jumps << instructions.size
              instructions << Instruction.encode_branch(Opcode::Jump, 0_u8, 0_i16)
              instructions[skip_idx] = Instruction.encode_jump_if_false(chk_reg, (instructions.size - skip_idx - 1).to_i16)
            end

            call_base = allocator.alloc_call_frame(arg_regs.size + 2)
            dest_call = call_base
            instructions << Instruction.encode_abc(Opcode::Move, (dest_call + 1).to_u8, self_reg, 0_u8)
            arg_regs.each_with_index do |ar, i|
              instructions << Instruction.encode_abc(Opcode::Move, (dest_call + 2 + i).to_u8, ar, 0_u8)
            end
            instructions << Instruction.encode_ab_imm(Opcode::Call, dest_call, f_idx.to_u16)
            (arg_regs.size + 1).times { |i| allocator.free_temp((dest_call + 1 + i).to_u8) }
            instructions << Instruction.encode_abc(Opcode::Move, dest, dest_call, 0_u8)
            allocator.free_temp(dest_call)

            end_pos = instructions.size
            end_jumps.each do |ej|
              instructions[ej] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - ej - 1).to_i16)
            end
          end

          arg_regs.each { |ar| allocator.free_temp(ar) }
          return dest
        elsif node.args.empty? && node.named_args.nil? && node.block.nil? && node.block_arg.nil? && allocator.get_local(node.name)
          v_reg = compile_node(Crystal::Var.new(node.name), allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, v_reg, 0_u8)
          return dest
        elsif (mm_self = cls.method_missing_macro) && !@program_defs.has_key?(node.name)
          expanded_self_mm = MacroExpander.expand_method_missing_ast(mm_self, node, @filename, allocator.local_map.keys)
          mm_sres = compile_node(expanded_self_mm, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, dest, mm_sres, 0_u8)
          allocator.free_temp(mm_sres)
          return dest
        end
      end

      # User function or module function call: func(args...) / Mod.func(args...)
      recv_mod_t = node.obj ? infer_expr_type(node.obj) : nil
      eff_mod_str = if recv_mod_t && @modules.has_key?(recv_mod_t)
                      recv_mod_t
                    elsif recv_mod_t && @modules.has_key?("Citrine::#{recv_mod_t}")
                      "Citrine::#{recv_mod_t}"
                    else
                      obj_str
                    end
      target_func_name = if !eff_mod_str.empty?
                           "#{eff_mod_str}.#{node.name}"
                         else
                           node.name
                         end

      exp_free_probe = node.args.any?(&.is_a?(Crystal::Splat)) ? expand_splat_args(node.args) : node.args
      named_free_cnt = node.named_args.try(&.size) || 0
      has_blk_free = !node.block.nil? || !node.block_arg.nil?
      func_idx = nil
      if !eff_mod_str.empty?
        parts = eff_mod_str.split("::")
        parts.size.times do |i|
          cand_prefix = parts[i..-1].join("::")
          [".", "::"].each do |sep|
            cand_name = "#{cand_prefix}#{sep}#{node.name}"
            if (found_k = (find_and_specialize_forall_callee(cand_name, node) ||
                           resolve_overloaded_callee(cand_name, exp_free_probe, named_free_cnt, has_blk_free))) && (idx = @function_indices[found_k]?)
              func_idx = idx
              break
            end
          end
          break if func_idx
        end
      end

      if (obj_str.empty? || obj_str == "self") && (ns = @current_namespace)
        parts = ns.split("::")
        parts.size.times do |i|
          cand_prefix = parts[0..(parts.size - 1 - i)].join("::")
          [".", "::"].each do |sep|
            cand_name = "#{cand_prefix}#{sep}#{node.name}"
            if (found_k = (find_and_specialize_forall_callee(cand_name, node) ||
                           resolve_overloaded_callee(cand_name, exp_free_probe, named_free_cnt, has_blk_free))) && (idx = @function_indices[found_k]?)
              func_idx = idx
              break
            end
          end
          break if func_idx
        end
      end

      if func_idx.nil?
        [target_func_name, "#{obj_str}::#{node.name}", node.name].each do |cand_b|
          next if cand_b.starts_with?("::")
          if (found_k = (find_and_specialize_forall_callee(cand_b, node) ||
                         resolve_overloaded_callee(cand_b, exp_free_probe, named_free_cnt, has_blk_free))) && (idx = @function_indices[found_k]?)
            func_idx = idx
            break
          end
        end
      end

      if func_idx.nil? && !eff_mod_str.empty?
        if mm_mod = @modules[eff_mod_str]?.try(&.method_missing_macro)
          old_ns_mm = @current_namespace
          @current_namespace = eff_mod_str
          expanded_mod_mm = MacroExpander.expand_method_missing_ast(mm_mod, node, @filename)
          mm_mres = compile_node(expanded_mod_mm, allocator, instructions, fn)
          @current_namespace = old_ns_mm
          instructions << Instruction.encode_abc(Opcode::Move, dest, mm_mres, 0_u8)
          allocator.free_temp(mm_mres)
          return dest
        end
      end

      if func_idx
        func_name = @functions[func_idx].name
        def_node = @program_defs[func_name]? ||
                   @program_defs[node.name]? ||
                   @program_defs[target_func_name]? ||
                   @program_defs["#{obj_str}::#{node.name}"]?

        # Direct zero-frame inline BSS read/write for trivial `@@cvar` module/class property getters & setters
        if def_node && node.block.nil? && node.block_arg.nil? && node.named_args.nil? &&
           (node.obj.nil? || node.obj.is_a?(Crystal::Path) || node.obj.is_a?(Crystal::Self))
          owner_full = if dot_i = func_name.index('.')
                         func_name[0...dot_i]
                       elsif col_i = func_name.rindex("::")
                         func_name[0...col_i]
                       else
                         @current_class.try(&.name) || @current_namespace || ""
                       end
          owner_short = owner_full.split("::").last
          if !owner_short.empty?
            if def_node.args.empty? && node.args.empty? && (cv_get = def_node.body).is_a?(Crystal::ClassVar)
              allocator.free_temp(dest)
              return emit_bss_slot_read("#{owner_short}::#{cv_get.name}", allocator, instructions)
            elsif def_node.args.size == 1 && node.args.size == 1 &&
                  !node.args[0].is_a?(Crystal::Splat) &&
                  (cv_set = def_node.body).is_a?(Crystal::Assign) &&
                  (cv_tgt = cv_set.target).is_a?(Crystal::ClassVar) &&
                  (cv_rhs = cv_set.value).is_a?(Crystal::Var) &&
                  cv_rhs.name == def_node.args[0].name.gsub(/^@/, "")
              prop_key = "#{owner_short}::#{cv_tgt.name}"
              cvar_t = @class_var_types[prop_key]? || @class_var_types["#{owner_full}::#{cv_tgt.name}"]? || infer_expr_type(node.args[0])
              if !is_c_record_type?(cvar_t) && !should_copy_struct_rhs?(node.args[0], cvar_t)
                val_r = compile_node(node.args[0], allocator, instructions, fn)
                if cvar_t
                  @class_var_types[prop_key] ||= cvar_t
                  @class_var_types["#{owner_full}::#{cv_tgt.name}"] ||= cvar_t
                end
                emit_bss_slot_write(prop_key, val_r, allocator, instructions)
                instructions << Instruction.encode_abc(Opcode::Move, dest, val_r, 0_u8)
                allocator.free_temp(val_r)
                return dest
              end
            end
          end
        end

        effective_args = bind_call_arguments(node, def_node)
        scratch_text_idx = non_escaping_sdk_text_arg_index(func_name)

        call_base = allocator.alloc_call_frame(effective_args.size + 1)
        dest_call = call_base
        effective_args.each_with_index do |arg, i|
          arg_reg = (scratch_text_idx == i) ? compile_non_escaping_text_arg(arg, allocator, instructions, fn) : compile_node(arg, allocator, instructions, fn)
          target_reg = (dest_call + 1_u8 + i.to_u8).to_u8
          instructions << Instruction.encode_abc(Opcode::Move, target_reg, arg_reg, 0_u8)
          allocator.free_temp(arg_reg)
        end
        instructions << Instruction.encode_ab_imm(Opcode::Call, dest_call, func_idx.to_u16)
        effective_args.size.times { |i| allocator.free_temp((dest_call + 1_u8 + i.to_u8).to_u8) }
        instructions << Instruction.encode_abc(Opcode::Move, dest, dest_call, 0_u8)
        allocator.free_temp(dest_call)
        return dest
      end

      instructions << Instruction.encode_load_nil(dest)
      dest
    end

    private def non_escaping_sdk_text_arg_index(func_name : String) : Int32?
      base_fn = func_name.split('$').first
      case base_fn
      when "Citrine::Draw2D.text", "Draw2D.text",
           "Citrine.draw_text_rotated",
           "Citrine::UI.label", "UI.label",
           "Citrine::UI.button", "UI.button",
           "Citrine::UI.slider_float", "UI.slider_float",
           "Citrine::UI.slider_int", "UI.slider_int",
           "Citrine::UI.checkbox", "UI.checkbox"
        0
      when "Citrine::Draw2D.font_text", "Draw2D.font_text",
           "Citrine.draw_text_ex"
        1
      when "Citrine::UI.panel", "UI.panel"
        4
      else
        nil
      end
    end

    private def is_builtin_non_class_type?(t : String?) : Bool
      return false if t.nil? || t.empty?
      clean = t.strip.gsub(/^::/, "")
      return false if clean == "Object" || clean == "Value" || clean == "Reference"
      return true if ["Int32", "UInt32", "Int16", "UInt16", "Int8", "UInt8", "Int64", "UInt64",
                      "Int", "Float32", "Float64", "Float", "Number", "Bool", "Char", "String",
                      "Symbol", "Nil", "Bytes", "Regex", "BitArray", "MemoryIO", "IO::Memory"].includes?(clean)
      ["Array(", "Array", "StaticArray(", "Hash(", "Hash", "Tuple(", "NamedTuple(",
       "Slice(", "Range(", "Pointer(", "Channel(", "Proc(", "Proc", "Box(", "Set(", "Deque("].any? { |pfx| clean == pfx || clean.starts_with?(pfx) }
    end

    private def expand_splat_args(args : Array(Crystal::ASTNode)) : Array(Crystal::ASTNode)
      return args.dup unless args.any?(&.is_a?(Crystal::Splat))
      out = [] of Crystal::ASTNode
      args.each do |arg|
        if arg.is_a?(Crystal::Splat)
          inner = arg.exp
          while inner.is_a?(Crystal::Expressions) && inner.expressions.size == 1
            inner = inner.expressions.first
          end
          if inner.is_a?(Crystal::TupleLiteral) || inner.is_a?(Crystal::ArrayLiteral)
            out.concat(inner.elements)
          elsif (inner_t = infer_expr_type(inner)) && (md = inner_t.match(/\ATuple\((.+)\)\z/))
            elem_types = split_top_level_type_args(md[1])
            next if elem_types.empty?
            @inline_counter += 1
            tmp_name = "__splat_#{@inline_counter}"
            @var_types[tmp_name] = inner_t
            elem_types.size.times do |idx|
              get_call = Crystal::Call.new(Crystal::Var.new(tmp_name), "[]", [Crystal::NumberLiteral.new(idx)] of Crystal::ASTNode)
              if idx == 0
                assign_tmp = Crystal::Assign.new(Crystal::Var.new(tmp_name), inner)
                out << Crystal::Expressions.new([assign_tmp, get_call] of Crystal::ASTNode)
              else
                out << get_call
              end
            end
          else
            compile_error("Splat argument '*#{inner}' in method call requires a statically-sized Tuple expression", arg)
          end
        else
          out << arg
        end
      end
      out
    end

    # Binds positional arguments, splat arguments (`*tuple`), variadic rest parameters (`*rest`),
    # Crystal named arguments (`foo: bar`), and parameter default values into the callee's sequence.
    private def bind_call_arguments(node : Crystal::Call, def_node : Crystal::Def?) : Array(Crystal::ASTNode)
      extra_proc_arg : Crystal::ASTNode? = nil
      if def_node && (barg_def = def_node.block_arg) && !barg_def.name.empty? && !has_yield_node?(def_node.body)
        if blk = node.block
          proc_in_types = barg_def.restriction.as?(Crystal::ProcNotation).try(&.inputs)
          p_args = blk.args.map_with_index do |ba, b_idx|
            Crystal::Arg.new(ba.name, restriction: proc_in_types.try(&.[b_idx]?))
          end
          extra_proc_arg = Crystal::ProcLiteral.new(Crystal::Def.new("->", p_args, blk.body))
        elsif ba = node.block_arg
          extra_proc_arg = ba
        end
      elsif ba = node.block_arg
        extra_proc_arg = ba
      end

      expanded_args = expand_splat_args(node.args.reject(&.is_a?(Crystal::DoubleSplat)))
      dsplat_nodes = node.args.select(Crystal::DoubleSplat)

      unless def_node
        res_args = expanded_args
        res_args << extra_proc_arg if extra_proc_arg
        return res_args
      end

      raw_params = def_node.args.reject { |a| a.name == "self" }
      supplied_positional = expanded_args

      # Handle variadic rest parameter (`def foo(a, *rest, b)`) if present on def_node
      has_self_lead = def_node.args.first?.try(&.name) == "self"
      raw_splat_idx = def_node.splat_index.try { |si| has_self_lead ? si - 1 : si }
      if raw_splat_idx && raw_splat_idx >= 0 && raw_splat_idx < raw_params.size
        has_synth_blk = extra_proc_arg && def_node.block_arg.try { |ba| !ba.name.empty? }
        non_blk_params = has_synth_blk ? raw_params[0...-1] : raw_params
        post_count = non_blk_params.size - raw_splat_idx - 1
        post_count = 0 if post_count < 0
        rest_end = supplied_positional.size - post_count
        rest_end = raw_splat_idx if rest_end < raw_splat_idx
        prefix_args = raw_splat_idx > 0 ? supplied_positional[0...::Math.min(raw_splat_idx, supplied_positional.size)] : [] of Crystal::ASTNode
        rest_elems = rest_end <= supplied_positional.size ? supplied_positional[raw_splat_idx...rest_end] : [] of Crystal::ASTNode
        suffix_args = rest_end < supplied_positional.size ? supplied_positional[rest_end..-1] : [] of Crystal::ASTNode
        supplied_positional = prefix_args + [Crystal::ArrayLiteral.new(rest_elems).as(Crystal::ASTNode)] + suffix_args
      end

      supplied_positional << extra_proc_arg if extra_proc_arg
      named = node.named_args
      return supplied_positional if (named.nil? || named.empty?) && dsplat_nodes.empty? && supplied_positional.size >= raw_params.size

      named_map = Hash(String, Crystal::ASTNode).new
      dsplat_inits = [] of Crystal::ASTNode
      passthrough_dsplat : Crystal::ASTNode? = nil
      dsplat_nodes.each do |ds|
        inner_ds = ds.exp
        while inner_ds.is_a?(Crystal::Expressions) && inner_ds.expressions.size == 1
          inner_ds = inner_ds.expressions.first
        end
        if inner_ds.is_a?(Crystal::NamedTupleLiteral)
          inner_ds.entries.each { |en| named_map[en.key] = en.value }
        elsif (ds_t = infer_expr_type(inner_ds)) && (md = ds_t.match(/\ANamedTuple\((.+)\)\z/))
          @inline_counter += 1
          ds_tmp = "__dsplat_#{@inline_counter}"
          @var_types[ds_tmp] = ds_t
          dsplat_inits << Crystal::Assign.new(Crystal::Var.new(ds_tmp), inner_ds)
          entries_meta = split_top_level_type_args(md[1])
          entries_meta.each do |em|
            if col = em.index(':')
              k_name = em[0...col].strip
              named_map[k_name] = Crystal::Call.new(Crystal::Var.new(ds_tmp), "[]", [Crystal::SymbolLiteral.new(k_name)] of Crystal::ASTNode)
            end
          end
        else
          passthrough_dsplat = inner_ds
        end
      end
      named.try(&.each { |na| named_map[na.name] = na.value })

      ds_param_name = def_node.double_splat.try { |dsp| dsp.name.empty? ? nil : dsp.name }
      claimed_named = Set(String).new
      if ds_param_name
        raw_params.each do |param|
          cp = param.name.gsub(/^@/, "")
          next if cp == ds_param_name
          claimed_named << cp
          claimed_named << param.external_name.gsub(/^@/, "")
        end
      end

      bound = Array(Crystal::ASTNode).new(raw_params.size)
      raw_params.each_with_index do |param, idx|
        clean_p = param.name.gsub(/^@/, "")
        ext_p = param.external_name.gsub(/^@/, "")
        if ds_param_name && clean_p == ds_param_name
          unclaimed = [] of Crystal::NamedTupleLiteral::Entry
          named_map.each do |nk, nv|
            next if claimed_named.includes?(nk)
            unclaimed << Crystal::NamedTupleLiteral::Entry.new(nk, nv)
          end
          if pt = passthrough_dsplat
            if unclaimed.empty?
              bound << pt
            else
              @inline_counter += 1
              pt_var = "__ds_merge_#{@inline_counter}"
              @var_types[pt_var] = "NamedTuple"
              merge_stmts = [Crystal::Assign.new(Crystal::Var.new(pt_var), pt).as(Crystal::ASTNode)]
              unclaimed.each do |uen|
                merge_stmts << Crystal::Call.new(Crystal::Var.new(pt_var), "[]=", [Crystal::SymbolLiteral.new(uen.key).as(Crystal::ASTNode), uen.value])
              end
              merge_stmts << Crystal::Var.new(pt_var)
              bound << Crystal::Expressions.new(merge_stmts)
            end
          else
            bound << Crystal::NamedTupleLiteral.new(unclaimed)
          end
        elsif idx < supplied_positional.size
          bound << supplied_positional[idx]
        elsif extra_proc_arg && def_node.block_arg.try(&.name) == clean_p
          bound << extra_proc_arg
        elsif named_map.has_key?(clean_p)
          bound << named_map[clean_p]
        elsif named_map.has_key?(ext_p)
          bound << named_map[ext_p]
        elsif def_val = param.default_value
          bound << def_val
        else
          bound << Crystal::NilLiteral.new
        end
      end
      if !dsplat_inits.empty? && !bound.empty?
        bound[0] = Crystal::Expressions.new(dsplat_inits + [bound[0]])
      end
      bound
    end
  end
end
