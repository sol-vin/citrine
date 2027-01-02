require "compiler/crystal/syntax"
require "./types"
require "./native_call_helpers"
require "../opcode"
require "../register_alloc"
require "../../runtime/memory_map"

module Citrine
  class BytecodeCompiler
    # Pre-scans a method or main body for local variables that are either:
    # 1. Closed over inside a `Crystal::ProcLiteral`, OR
    # 2. Addressed via `pointerof(var)` (`Crystal::PointerOf`).
    # Those variables are stored in Heap `Box`es (`0xF009`) so closures and pointers share live mutable storage!
    private def scan_boxed_locals(node : Crystal::ASTNode?, candidate_locals : Set(String), out_boxed : Set(String), inside_proc : Bool = false, proc_bound : Set(String)? = nil)
      return unless node
      case node
      when Crystal::PointerOf
        if node.exp.is_a?(Crystal::Var)
          vname = node.exp.as(Crystal::Var).name
          out_boxed << vname if vname != "self"
        end
        scan_boxed_locals(node.exp, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::Out
        if node.exp.is_a?(Crystal::Var)
          vname = node.exp.as(Crystal::Var).name
          candidate_locals << vname unless inside_proc
          out_boxed << vname if vname != "self"
        end
      when Crystal::ProcLiteral
        inner_bound = proc_bound ? proc_bound.dup : Set(String).new
        node.def.args.each { |a| inner_bound << a.name }
        scan_boxed_locals(node.def.body, candidate_locals, out_boxed, true, inner_bound)
      when Crystal::ProcPointer
        if recv = node.obj
          inner_bound = proc_bound ? proc_bound.dup : Set(String).new
          scan_boxed_locals(recv, candidate_locals, out_boxed, true, inner_bound)
        end
      when Crystal::Var
        if inside_proc && candidate_locals.includes?(node.name) && !(proc_bound.try(&.includes?(node.name)) == true) && node.name != "self"
          out_boxed << node.name
        end
      when Crystal::Assign
        if node.target.is_a?(Crystal::Var)
          tname = node.target.as(Crystal::Var).name
          if !inside_proc
            candidate_locals << tname
          elsif candidate_locals.includes?(tname) && !(proc_bound.try(&.includes?(tname)) == true) && tname != "self"
            out_boxed << tname
          end
        else
          scan_boxed_locals(node.target, candidate_locals, out_boxed, inside_proc, proc_bound)
        end
        scan_boxed_locals(node.value, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::OpAssign
        if node.target.is_a?(Crystal::Var)
          tname = node.target.as(Crystal::Var).name
          if !inside_proc
            candidate_locals << tname
          elsif candidate_locals.includes?(tname) && !(proc_bound.try(&.includes?(tname)) == true) && tname != "self"
            out_boxed << tname
          end
        else
          scan_boxed_locals(node.target, candidate_locals, out_boxed, inside_proc, proc_bound)
        end
        scan_boxed_locals(node.value, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::TypeDeclaration
        if node.var.is_a?(Crystal::Var) && !inside_proc
          candidate_locals << node.var.as(Crystal::Var).name
        end
        scan_boxed_locals(node.value, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::UninitializedVar
        if node.var.is_a?(Crystal::Var) && !inside_proc
          candidate_locals << node.var.as(Crystal::Var).name
        end
      when Crystal::MultiAssign
        node.targets.each do |t|
          if t.is_a?(Crystal::Var) && !inside_proc
            candidate_locals << t.name
          elsif inside_proc && t.is_a?(Crystal::Var) && candidate_locals.includes?(t.name) && !(proc_bound.try(&.includes?(t.name)) == true)
            out_boxed << t.name
          end
        end
        node.values.each { |v| scan_boxed_locals(v, candidate_locals, out_boxed, inside_proc, proc_bound) }
      when Crystal::Expressions
        node.expressions.each { |e| scan_boxed_locals(e, candidate_locals, out_boxed, inside_proc, proc_bound) }
      when Crystal::If
        scan_boxed_locals(node.cond, candidate_locals, out_boxed, inside_proc, proc_bound)
        scan_boxed_locals(node.then, candidate_locals, out_boxed, inside_proc, proc_bound)
        scan_boxed_locals(node.else, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::Unless
        scan_boxed_locals(node.cond, candidate_locals, out_boxed, inside_proc, proc_bound)
        scan_boxed_locals(node.then, candidate_locals, out_boxed, inside_proc, proc_bound)
        scan_boxed_locals(node.else, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::While
        scan_boxed_locals(node.cond, candidate_locals, out_boxed, inside_proc, proc_bound)
        scan_boxed_locals(node.body, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::Until
        scan_boxed_locals(node.cond, candidate_locals, out_boxed, inside_proc, proc_bound)
        scan_boxed_locals(node.body, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::Case
        scan_boxed_locals(node.cond, candidate_locals, out_boxed, inside_proc, proc_bound)
        node.whens.each { |w| scan_boxed_locals(w.body, candidate_locals, out_boxed, inside_proc, proc_bound) }
        scan_boxed_locals(node.else, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::ExceptionHandler
        scan_boxed_locals(node.body, candidate_locals, out_boxed, inside_proc, proc_bound)
        node.rescues.try(&.each do |r|
          if !inside_proc && (rn = r.name)
            candidate_locals << rn
          end
          scan_boxed_locals(r.body, candidate_locals, out_boxed, inside_proc, proc_bound)
        end)
        scan_boxed_locals(node.else, candidate_locals, out_boxed, inside_proc, proc_bound)
        scan_boxed_locals(node.ensure, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::BinaryOp
        scan_boxed_locals(node.left, candidate_locals, out_boxed, inside_proc, proc_bound)
        scan_boxed_locals(node.right, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::Not
        scan_boxed_locals(node.exp, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::Return, Crystal::Break, Crystal::Next, Crystal::Splat
        scan_boxed_locals(node.exp, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::ArrayLiteral
        node.elements.each { |e| scan_boxed_locals(e, candidate_locals, out_boxed, inside_proc, proc_bound) }
      when Crystal::TupleLiteral
        node.elements.each { |e| scan_boxed_locals(e, candidate_locals, out_boxed, inside_proc, proc_bound) }
      when Crystal::StringInterpolation
        node.expressions.each { |e| scan_boxed_locals(e, candidate_locals, out_boxed, inside_proc, proc_bound) }
      when Crystal::RangeLiteral
        scan_boxed_locals(node.from, candidate_locals, out_boxed, inside_proc, proc_bound)
        scan_boxed_locals(node.to, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::IsA
        scan_boxed_locals(node.obj, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::Cast, Crystal::NilableCast
        scan_boxed_locals(node.obj, candidate_locals, out_boxed, inside_proc, proc_bound)
      when Crystal::HashLiteral
        node.entries.each { |en| scan_boxed_locals(en.key, candidate_locals, out_boxed, inside_proc, proc_bound); scan_boxed_locals(en.value, candidate_locals, out_boxed, inside_proc, proc_bound) }
      when Crystal::NamedTupleLiteral
        node.entries.each { |en| scan_boxed_locals(en.value, candidate_locals, out_boxed, inside_proc, proc_bound) }
      when Crystal::Call
        if inside_proc && node.obj.nil? && node.args.empty? && node.block.nil? && candidate_locals.includes?(node.name) && !(proc_bound.try(&.includes?(node.name)) == true)
          out_boxed << node.name
        end
        scan_boxed_locals(node.obj, candidate_locals, out_boxed, inside_proc, proc_bound)
        node.args.each { |a| scan_boxed_locals(a, candidate_locals, out_boxed, inside_proc, proc_bound) }
        node.named_args.try(&.each { |na| scan_boxed_locals(na.value, candidate_locals, out_boxed, inside_proc, proc_bound) })
        scan_boxed_locals(node.block_arg, candidate_locals, out_boxed, inside_proc, proc_bound)
        if blk = node.block
          captures_as_proc = inside_proc || call_may_capture_block_as_proc?(node)
          if !captures_as_proc
            blk.args.each { |ba| candidate_locals << ba.name unless ba.name.empty? }
          end
          b_bound = if proc_bound
                      proc_bound.dup
                    elsif captures_as_proc
                      Set(String).new
                    else
                      nil
                    end
          if b_bound
            blk.args.each { |ba| b_bound << ba.name unless ba.name.empty? }
          end
          scan_boxed_locals(blk.body, candidate_locals, out_boxed, captures_as_proc, b_bound)
        end
      end
    end

    # Returns true if `node` has a literal block and any matching definition in `@program_defs`
    # captures `&block` as a first-class `Proc` (rather than yielding inline via `yield`).
    private def call_may_capture_block_as_proc?(node : Crystal::Call) : Bool
      return false unless node.block
      if obj = node.obj
        return false if obj.is_a?(Crystal::ArrayLiteral) || obj.is_a?(Crystal::RangeLiteral) ||
                        obj.is_a?(Crystal::HashLiteral) || obj.is_a?(Crystal::NumberLiteral) ||
                        obj.is_a?(Crystal::StringLiteral)
      end
      mname = node.name
      obj_s = node.obj ? node.obj.to_s : ""
      if (obj_s.empty? || obj_s == "Citrine") && ["main_loop", "draw", "draw_2d", "draw_3d", "gl"].includes?(mname)
        return false
      elsif (obj_s == "Draw3D" || obj_s == "Citrine::Draw3D") && mname == "mode"
        return false
      end
      @program_defs.each do |dkey, dnode|
        barg = dnode.block_arg
        next unless barg && !barg.name.empty?
        base_key = dkey.split("$").first
        matched = if node.obj.nil?
                    base_key == mname || base_key.ends_with?("##{mname}") || base_key.ends_with?(".#{mname}")
                  else
                    base_key.ends_with?("##{mname}") || base_key.ends_with?(".#{mname}") || base_key.ends_with?("::#{mname}")
                  end
        return true if matched && !has_yield_node?(dnode.body)
      end
      false
    end

    private def uses_self_or_ivar?(node : Crystal::ASTNode?) : Bool
      return false unless node
      case node
      when Crystal::Self, Crystal::InstanceVar
        true
      when Crystal::Expressions
        node.expressions.any? { |e| uses_self_or_ivar?(e) }
      when Crystal::Assign
        uses_self_or_ivar?(node.target) || uses_self_or_ivar?(node.value)
      when Crystal::OpAssign
        uses_self_or_ivar?(node.target) || uses_self_or_ivar?(node.value)
      when Crystal::If
        uses_self_or_ivar?(node.cond) || uses_self_or_ivar?(node.then) || uses_self_or_ivar?(node.else)
      when Crystal::Unless
        uses_self_or_ivar?(node.cond) || uses_self_or_ivar?(node.then) || uses_self_or_ivar?(node.else)
      when Crystal::While
        uses_self_or_ivar?(node.cond) || uses_self_or_ivar?(node.body)
      when Crystal::BinaryOp
        uses_self_or_ivar?(node.left) || uses_self_or_ivar?(node.right)
      when Crystal::StringInterpolation
        node.expressions.any? { |e| uses_self_or_ivar?(e) }
      when Crystal::Call
        if node.obj.nil? && @current_self_reg != nil && @current_class != nil
          cname = @current_class.not_nil!.name
          mname = node.name
          if @program_defs.keys.any? { |k| k.starts_with?("#{cname}##{mname}$") || k == "#{cname}##{mname}" }
            return true
          end
        end
        uses_self_or_ivar?(node.obj) || node.args.any? { |a| uses_self_or_ivar?(a) } || uses_self_or_ivar?(node.block.try(&.body))
      else
        false
      end
    end

    private def compile_proc_literal(
      node : Crystal::ProcLiteral,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      dest = allocator.alloc_temp
      pdef = node.def
      user_arg_names = pdef.args.map(&.name)
      arity = user_arg_names.size

      bound = Set(String).new(user_arg_names)
      captured_vars = [] of String
      collect_free_vars(pdef.body, allocator, bound, captured_vars)
      captures_self = @current_self_reg != nil && uses_self_or_ivar?(pdef.body)

      needs_env = !captured_vars.empty? || captures_self
      fn_arg_names = needs_env ? (user_arg_names + ["__proc_env"]) : user_arg_names
      proc_fn_name = "__proc_#{@functions.size}"
      proc_fn = CompiledFunction.new(proc_fn_name, fn_arg_names.size.to_u8)
      proc_alloc = RegisterAllocator.new(fn_arg_names)
      proc_insts = [] of Instruction

      captured_vars.each do |cv|
        ensure_var_boxed_in_frame(cv, allocator, instructions)
      end

      saved_class = @current_class
      saved_self_reg = @current_self_reg
      saved_var_types = @var_types.dup
      saved_boxed = @boxed_vars
      saved_alloc_boxes = @allocated_boxes
      saved_breaks = @break_scopes
      saved_nexts = @next_scopes
      saved_inl_rets = @inline_return_scopes
      saved_yields = @yield_contexts
      saved_unwinds = @unwind_stack

      outer_boxed_captures = captured_vars.select { |cv| saved_boxed.includes?(cv) }
      inner_boxed = Set(String).new(outer_boxed_captures)
      inner_cands = Set(String).new(user_arg_names)
      scan_boxed_locals(pdef.body, inner_cands, inner_boxed)

      @boxed_vars = inner_boxed
      @allocated_boxes = Set(String).new(outer_boxed_captures)
      @break_scopes = [] of BreakScope
      @next_scopes = [] of NextScope
      @inline_return_scopes = [] of BreakScope
      @yield_contexts = [] of YieldContext
      @unwind_stack = [] of UnwindEntry

      pdef.args.each do |arg|
        if r = arg.restriction
          @var_types[arg.name] = normalize_type_name(r.to_s)
        end
        if @boxed_vars.includes?(arg.name) && !@allocated_boxes.includes?(arg.name)
          arg_reg = proc_alloc.get_local(arg.name).not_nil!
          box_r = emit_native_call(NativeId::BoxNew, [arg_reg], proc_alloc, proc_insts)
          proc_insts << Instruction.encode_abc(Opcode::Move, arg_reg, box_r, 0_u8)
          proc_alloc.free_temp(box_r)
          @allocated_boxes << arg.name
        end
      end

      if needs_env
        env_param_reg = proc_alloc.get_local("__proc_env").not_nil!
        slot_idx = 0
        if captures_self
          self_loc = proc_alloc.allocate_local("__proc_self")
          slot_r = emit_int32_const_reg(slot_idx, proc_alloc, proc_insts)
          emit_native_call(NativeId::ArrayGet, [env_param_reg, slot_r], proc_alloc, proc_insts, self_loc)
          proc_alloc.free_temp(slot_r)
          @current_self_reg = self_loc
          slot_idx += 1
        else
          @current_self_reg = nil
        end

        captured_vars.each do |cv|
          cv_loc = proc_alloc.allocate_local(cv)
          slot_r = emit_int32_const_reg(slot_idx, proc_alloc, proc_insts)
          emit_native_call(NativeId::ArrayGet, [env_param_reg, slot_r], proc_alloc, proc_insts, cv_loc)
          proc_alloc.free_temp(slot_r)
          slot_idx += 1
        end
      else
        @current_self_reg = nil
      end

      ret_reg = compile_block_body(pdef.body, proc_alloc, proc_insts, proc_fn)
      proc_insts << Instruction.encode_ab_imm(Opcode::Return, ret_reg, 0_u16)
      proc_fn.num_registers = proc_alloc.max_registers
      proc_fn.instructions = proc_insts
      func_idx = register_compiled_function(proc_fn)

      @current_class = saved_class
      @current_self_reg = saved_self_reg
      @var_types = saved_var_types
      @boxed_vars = saved_boxed
      @allocated_boxes = saved_alloc_boxes
      @break_scopes = saved_breaks
      @next_scopes = saved_nexts
      @inline_return_scopes = saved_inl_rets
      @yield_contexts = saved_yields
      @unwind_stack = saved_unwinds

      env_reg = allocator.alloc_temp
      if needs_env
        total_slots = captured_vars.size + (captures_self ? 1 : 0)
        cap_r = emit_int32_const_reg(total_slots, allocator, instructions)
        emit_native_call(NativeId::ArrayNew, [cap_r], allocator, instructions, env_reg)
        allocator.free_temp(cap_r)

        if captures_self && (sreg = @current_self_reg)
          dummy = emit_native_call(NativeId::ArrayPush, [env_reg, sreg], allocator, instructions)
          allocator.free_temp(dummy)
        end

        captured_vars.each do |cv|
          box_reg = allocator.get_local(cv).not_nil!
          dummy = emit_native_call(NativeId::ArrayPush, [env_reg, box_reg], allocator, instructions)
          allocator.free_temp(dummy)
        end
      else
        instructions << Instruction.encode_load_int(env_reg, 0_u16)
      end

      seq_new = allocator.alloc_contiguous(3)
      instructions << Instruction.encode_load_int(seq_new, func_idx)
      instructions << Instruction.encode_abc(Opcode::Move, (seq_new + 1).to_u8, env_reg, 0_u8)
      instructions << Instruction.encode_load_int((seq_new + 2).to_u8, arity)
      instructions << Instruction.new(Instruction.call_native_raw(dest, seq_new, NativeId::ProcNew))
      allocator.free_temp(env_reg)
      3.times { |i| allocator.free_temp((seq_new + i).to_u8) }
      dest
    end

    private def compile_proc_pointer(
      node : Crystal::ProcPointer,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      arity = node.args.size
      if recv = node.obj
        recv_s = recv.to_s.strip.gsub(/^::/, "")
        if imp = (@c_import_map["#{recv_s}.#{node.name}"]? || (@current_namespace ? @c_import_map["#{@current_namespace}::#{recv_s}.#{node.name}"]? : nil))
          dest = allocator.alloc_temp
          raw_addr_r = emit_c_abi_dispatch(CAbiDispatchOp::IMPORT_FN_ADDR, [imp.import_idx] of (UInt8 | Int32), allocator, instructions)
          proc_t_str = "Proc(#{(imp.param_types + [imp.return_type]).join(", ")})"
          wrap_raw_c_fn_ptr_as_proc(raw_addr_r, proc_t_str, allocator, instructions, dest)
          allocator.free_temp(raw_addr_r)
          return dest
        end

        # Direct stateless module/class function ProcPointer (`->Mod.fn` with or without explicit arg types)
        if recv.is_a?(Crystal::Path)
          cand_keys = ["#{recv_s}.#{node.name}", "#{recv_s}::#{node.name}"]
          if ns = @current_namespace
            cand_keys << "#{ns}::#{recv_s}.#{node.name}"
            cand_keys << "#{ns}::#{recv_s}::#{node.name}"
          end
          cand_keys.each do |ck|
            f_idx = (arity > 0 ? @function_indices["#{ck}$#{arity}"]? : nil) || @function_indices[ck]?
            if f_idx
              dest = allocator.alloc_temp
              eff_arity = arity > 0 ? arity : (@functions[f_idx]?.try(&.argc.to_i32) || 0)
              seq_new = allocator.alloc_contiguous(3)
              instructions << Instruction.encode_load_int(seq_new, f_idx)
              instructions << Instruction.encode_load_int((seq_new + 1).to_u8, 0_u16)
              instructions << Instruction.encode_load_int((seq_new + 2).to_u8, eff_arity)
              instructions << Instruction.new(Instruction.call_native_raw(dest, seq_new, NativeId::ProcNew))
              3.times { |i| allocator.free_temp((seq_new + i).to_u8) }
              return dest
            end
          end
        end

        synth_args = node.args.map_with_index do |t_node, idx|
          Crystal::Arg.new("__parg_#{idx}", restriction: t_node)
        end
        call_args = synth_args.map { |sa| Crystal::Var.new(sa.name).as(Crystal::ASTNode) }
        call_expr = Crystal::Call.new(recv.clone, node.name, call_args)
        synth_lit = Crystal::ProcLiteral.new(Crystal::Def.new("->", synth_args, call_expr))
        return compile_proc_literal(synth_lit, allocator, instructions, fn)
      end

      dest = allocator.alloc_temp
      func_idx = (arity > 0 ? @function_indices["#{node.name}$#{arity}"]? : nil) ||
                 @function_indices["#{node.name}$0"]?.try { |idx| arity == 0 ? idx : nil } ||
                 @function_indices[node.name]?

      if func_idx.nil? && (ns = @current_namespace)
        parts = ns.split("::")
        parts.size.times do |i|
          cand_prefix = parts[0..(parts.size - 1 - i)].join("::")
          [".", "::"].each do |sep|
            ck = "#{cand_prefix}#{sep}#{node.name}"
            f_idx = (arity > 0 ? @function_indices["#{ck}$#{arity}"]? : @function_indices["#{ck}$0"]?) ||
                    @function_indices[ck]?
            if f_idx
              func_idx = f_idx
              break
            end
          end
          break if func_idx
        end
      end

      if func_idx.nil? && @current_class
        synth_args = node.args.map_with_index do |t_node, idx|
          Crystal::Arg.new("__parg_#{idx}", restriction: t_node)
        end
        call_args = synth_args.map { |sa| Crystal::Var.new(sa.name).as(Crystal::ASTNode) }
        call_expr = Crystal::Call.new(Crystal::Self.new, node.name, call_args)
        synth_lit = Crystal::ProcLiteral.new(Crystal::Def.new("->", synth_args, call_expr))
        return compile_proc_literal(synth_lit, allocator, instructions, fn)
      end

      unless func_idx
        compile_error("Undefined function '#{node.name}' for ProcPointer", node)
      end

      eff_arity = arity > 0 ? arity : (@functions[func_idx]?.try(&.argc.to_i32) || 0)
      seq_new = allocator.alloc_contiguous(3)
      instructions << Instruction.encode_load_int(seq_new, func_idx)
      instructions << Instruction.encode_load_int((seq_new + 1).to_u8, 0_u16)
      instructions << Instruction.encode_load_int((seq_new + 2).to_u8, eff_arity)
      instructions << Instruction.new(Instruction.call_native_raw(dest, seq_new, NativeId::ProcNew))
      3.times { |i| allocator.free_temp((seq_new + i).to_u8) }
      dest
    end

    private def ensure_var_boxed_in_frame(var_name : String, allocator : RegisterAllocator, instructions : Array(Instruction))
      return unless @boxed_vars.includes?(var_name)
      return if @allocated_boxes.includes?(var_name)
      loc_reg = allocator.allocate_local(var_name)
      nil_r = allocator.alloc_temp
      instructions << Instruction.encode_load_nil(nil_r)
      emit_native_call(NativeId::BoxNew, [nil_r], allocator, instructions, loc_reg)
      allocator.free_temp(nil_r)
      @allocated_boxes << var_name
    end

    private def compile_pointer_of(
      node : Crystal::PointerOf,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      dest = allocator.alloc_temp
      exp = node.exp
      case exp
      when Crystal::Var
        if is_c_record_type?(@var_types[exp.name]?)
          if @boxed_vars.includes?(exp.name)
            ensure_var_boxed_in_frame(exp.name, allocator, instructions)
            box_reg = allocator.get_local(exp.name).not_nil!
            emit_native_call(NativeId::BoxUnbox, [box_reg], allocator, instructions, dest)
          elsif loc_r = allocator.get_local(exp.name)
            instructions << Instruction.encode_abc(Opcode::Move, dest, loc_r, 0_u8)
          else
            instructions << Instruction.encode_load_nil(dest)
          end
          dest
        else
          ensure_var_boxed_in_frame(exp.name, allocator, instructions)
          box_reg = allocator.get_local(exp.name).not_nil!
          instructions << Instruction.encode_abc(Opcode::Move, dest, box_reg, 0_u8)
          dest
        end
      when Crystal::ReadInstanceVar
        fname = exp.name.gsub(/^@/, "")
        if tup = try_compile_c_record_address_expr(exp.obj, allocator, instructions, fn)
          rec_layout, base_r, _ = tup
          if fld = rec_layout.field_map[fname]?
            off_r = emit_int32_const_reg(fld.byte_offset, allocator, instructions)
            instructions << Instruction.encode_rrr(Opcode::Add, AddSubOp::AddI32.value, dest, base_r, off_r)
            allocator.free_temp(off_r)
            allocator.free_temp(base_r)
            return dest
          end
          allocator.free_temp(base_r)
        end
        recv_r = compile_node(exp.obj, allocator, instructions, fn)
        rt = infer_expr_type(exp.obj)
        cls = rt ? (@classes[rt]? || @classes[rt.split("::").last]?) : nil
        if cls && (f_idx = cls.fields[fname]?)
          off_reg = emit_int32_const_reg(f_idx * 4, allocator, instructions)
          emit_native_call(NativeId::PointerOffset, [recv_r, off_reg], allocator, instructions, dest)
          allocator.free_temp(off_reg)
        else
          instructions << Instruction.encode_load_nil(dest)
        end
        allocator.free_temp(recv_r)
        dest
      when Crystal::InstanceVar
        if (cls = @current_class) && (self_reg = @current_self_reg)
          clean_iv = exp.name.gsub(/^@/, "")
          f_idx = cls.field_index(exp.name)
          if is_c_record_type?(cls.field_types[clean_iv]?)
            f_reg = emit_int32_const_reg(f_idx, allocator, instructions)
            emit_native_call(NativeId::ObjectGetField, [self_reg, f_reg], allocator, instructions, dest)
            allocator.free_temp(f_reg)
          else
            off_reg = emit_int32_const_reg(f_idx * 4, allocator, instructions)
            emit_native_call(NativeId::PointerOffset, [self_reg, off_reg], allocator, instructions, dest)
            allocator.free_temp(off_reg)
          end
          dest
        else
          instructions << Instruction.encode_load_nil(dest)
          dest
        end
      when Crystal::ClassVar
        raw_scope = @current_class.try(&.name) || @current_namespace || fn.name.split("#").first.split(".").first
        scope = raw_scope.split("::").last
        prop_key = "#{scope}::#{exp.name}"
        cvar_t = @class_var_types[prop_key]? || @class_var_types["#{raw_scope}::#{exp.name}"]?
        if is_c_record_type?(cvar_t)
          allocator.free_temp(dest)
          return emit_bss_slot_read(prop_key, allocator, instructions)
        end
        prop_offset = @class_prop_offsets[prop_key] ||= @class_prop_offsets.size
        addr_val = @class_prop_base + (prop_offset.to_u32 * 4)
        c_idx = add_constant(ConstValue.new(ConstType::Int32, int_val: addr_val.to_i32))
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, c_idx.to_u16)
        dest
      when Crystal::Global
        prop_key = "$global::#{exp.name}"
        if is_c_record_type?(@var_types[exp.name]?)
          allocator.free_temp(dest)
          return emit_bss_slot_read(prop_key, allocator, instructions)
        end
        prop_offset = @class_prop_offsets[prop_key] ||= @class_prop_offsets.size
        addr_val = @class_prop_base + (prop_offset.to_u32 * 4)
        c_idx = add_constant(ConstValue.new(ConstType::Int32, int_val: addr_val.to_i32))
        instructions << Instruction.encode_ab_imm(Opcode::LoadConst, dest, c_idx.to_u16)
        dest
      else
        compile_error("pointerof target must be a variable, instance variable, or class variable", node)
      end
    end
  end
end
