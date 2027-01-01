require "compiler/crystal/syntax"
require "./types"

module Citrine
  class Inliner < Crystal::Transformer
    def initialize(
      @param_map : Hash(String, String),
      @self_var_name : String?,
      @target_class : ClassInfo? = nil,
      @self_module_path : Crystal::Path? = nil,
    )
    end

    def transform(node : Crystal::Var)
      if node.name == "self"
        if mpath = @self_module_path
          return mpath.clone
        elsif sname = @self_var_name
          return Crystal::Var.new(sname)
        end
      end
      if new_name = @param_map[node.name]?
        Crystal::Var.new(new_name)
      else
        node
      end
    end

    def transform(node : Crystal::Call)
      if node.obj.nil? && node.args.empty? && node.block.nil? && (new_name = @param_map[node.name]?)
        return Crystal::Var.new(new_name)
      end
      super
    end

    def transform(node : Crystal::Block)
      new_args = node.args.map do |arg|
        if new_name = @param_map[arg.name]?
          Crystal::Var.new(new_name)
        else
          arg
        end
      end
      new_unpacks = node.unpacks.try do |um|
        res = Hash(Int32, Crystal::Expressions).new
        um.each do |k, exprs|
          res[k] = exprs.transform(self).as(Crystal::Expressions)
        end
        res
      end
      new_body = node.body.transform(self)
      Crystal::Block.new(new_args, new_body, node.splat_index, new_unpacks)
    end

    def transform(node : Crystal::Self)
      if mpath = @self_module_path
        mpath.clone
      elsif sname = @self_var_name
        Crystal::Var.new(sname)
      else
        node
      end
    end

    def transform(node : Crystal::Yield)
      new_exps = node.exps.map { |e| e.transform(self).as(Crystal::ASTNode) }
      new_scope = node.scope.try { |s| s.transform(self).as(Crystal::ASTNode) }
      Crystal::Yield.new(new_exps, new_scope)
    end
  end

  # Replaces a block parameter representing a module namespace (`|d|` -> `Citrine::Draw2D`, `|ui|` -> `Citrine::UI`)
  class ModuleAliasSubstituter < Crystal::Transformer
    def initialize(@var_name : String, @module_path : Crystal::Path)
    end

    def transform(node : Crystal::Var)
      node.name == @var_name ? @module_path.clone : node
    end

    def transform(node : Crystal::Call)
      if node.obj.nil? && node.args.empty? && node.block.nil? && node.name == @var_name
        return @module_path.clone
      end
      super
    end

    def transform(node : Crystal::Block)
      return node if node.args.any? { |a| a.name == @var_name }
      super
    end
  end

  class BytecodeCompiler
    private def has_yield_node?(node : Crystal::ASTNode?) : Bool
      return false if node.nil?
      case node
      when Crystal::Yield
        true
      when Crystal::Expressions
        node.expressions.any? { |e| has_yield_node?(e) }
      when Crystal::If
        has_yield_node?(node.cond) || has_yield_node?(node.then) || has_yield_node?(node.else)
      when Crystal::Unless
        has_yield_node?(node.cond) || has_yield_node?(node.then) || has_yield_node?(node.else)
      when Crystal::While
        has_yield_node?(node.cond) || has_yield_node?(node.body)
      when Crystal::Until
        has_yield_node?(node.cond) || has_yield_node?(node.body)
      when Crystal::Case
        has_yield_node?(node.cond) || node.whens.any? { |w| has_yield_node?(w.body) } || has_yield_node?(node.else)
      when Crystal::Assign
        has_yield_node?(node.value)
      when Crystal::OpAssign
        has_yield_node?(node.target) || has_yield_node?(node.value)
      when Crystal::MultiAssign
        node.values.any? { |v| has_yield_node?(v) }
      when Crystal::BinaryOp
        has_yield_node?(node.left) || has_yield_node?(node.right)
      when Crystal::Not
        has_yield_node?(node.exp)
      when Crystal::Return, Crystal::Break, Crystal::Next
        has_yield_node?(node.exp)
      when Crystal::ExceptionHandler
        has_yield_node?(node.body) ||
          node.rescues.try(&.any? { |r| has_yield_node?(r.body) }) == true ||
          has_yield_node?(node.else) ||
          has_yield_node?(node.ensure)
      when Crystal::ArrayLiteral
        node.elements.any? { |e| has_yield_node?(e) }
      when Crystal::TupleLiteral
        node.elements.any? { |e| has_yield_node?(e) }
      when Crystal::HashLiteral
        node.entries.any? { |en| has_yield_node?(en.key) || has_yield_node?(en.value) }
      when Crystal::Call
        has_yield_node?(node.obj) ||
          node.args.any? { |a| has_yield_node?(a) } ||
          (node.block ? has_yield_node?(node.block.not_nil!.body) : false)
      else
        false
      end
    end

    private def collect_def_locals(node : Crystal::ASTNode?, out_names : Set(String))
      return unless node
      case node
      when Crystal::Expressions
        node.expressions.each { |e| collect_def_locals(e, out_names) }
      when Crystal::Assign
        if node.target.is_a?(Crystal::Var)
          out_names << node.target.as(Crystal::Var).name
        else
          collect_def_locals(node.target, out_names)
        end
        collect_def_locals(node.value, out_names)
      when Crystal::OpAssign
        if node.target.is_a?(Crystal::Var)
          out_names << node.target.as(Crystal::Var).name
        else
          collect_def_locals(node.target, out_names)
        end
        collect_def_locals(node.value, out_names)
      when Crystal::MultiAssign
        node.targets.each do |t|
          out_names << t.name if t.is_a?(Crystal::Var)
        end
        node.values.each { |v| collect_def_locals(v, out_names) }
      when Crystal::TypeDeclaration
        if node.var.is_a?(Crystal::Var)
          out_names << node.var.as(Crystal::Var).name
        end
        collect_def_locals(node.value, out_names)
      when Crystal::UninitializedVar
        if node.var.is_a?(Crystal::Var)
          out_names << node.var.as(Crystal::Var).name
        end
      when Crystal::If
        collect_def_locals(node.cond, out_names)
        collect_def_locals(node.then, out_names)
        collect_def_locals(node.else, out_names)
      when Crystal::Unless
        collect_def_locals(node.cond, out_names)
        collect_def_locals(node.then, out_names)
        collect_def_locals(node.else, out_names)
      when Crystal::While
        collect_def_locals(node.cond, out_names)
        collect_def_locals(node.body, out_names)
      when Crystal::Until
        collect_def_locals(node.cond, out_names)
        collect_def_locals(node.body, out_names)
      when Crystal::Case
        collect_def_locals(node.cond, out_names)
        node.whens.each { |w| collect_def_locals(w.body, out_names) }
        collect_def_locals(node.else, out_names)
      when Crystal::ExceptionHandler
        collect_def_locals(node.body, out_names)
        node.rescues.try(&.each do |r|
          if rname = r.name
            out_names << rname
          end
          collect_def_locals(r.body, out_names)
        end)
        collect_def_locals(node.else, out_names)
        collect_def_locals(node.ensure, out_names)
      when Crystal::Call
        collect_def_locals(node.obj, out_names)
        node.args.each { |a| collect_def_locals(a, out_names) }
        collect_def_locals(node.block_arg, out_names)
        if b = node.block
          b.args.each { |ba| out_names << ba.name unless ba.name.empty? }
          b.unpacks.try(&.each_value do |exprs|
            exprs.expressions.each do |u|
              out_names << u.name if u.is_a?(Crystal::Var)
            end
          end)
          collect_def_locals(b.body, out_names)
        end
      when Crystal::BinaryOp
        collect_def_locals(node.left, out_names)
        collect_def_locals(node.right, out_names)
      when Crystal::Not
        collect_def_locals(node.exp, out_names)
      when Crystal::Return, Crystal::Break, Crystal::Next, Crystal::Splat
        collect_def_locals(node.exp, out_names)
      when Crystal::Yield
        node.exps.each { |e| collect_def_locals(e, out_names) }
        collect_def_locals(node.scope, out_names)
      end
    end

    private def inline_block_call(
      call_node : Crystal::Call,
      def_node : Crystal::Def,
      block : Crystal::Block,
      allocator : RegisterAllocator,
      instructions : Array(Instruction),
      fn : CompiledFunction,
    ) : UInt8
      @inline_counter += 1
      prefix = "__inl_#{@inline_counter}"

      self_var_name : String? = nil
      old_self_reg = @current_self_reg
      old_class = @current_class
      old_namespace = @current_namespace
      old_with_scopes = @with_scopes.dup

      # Evaluate receiver and arguments in caller's context BEFORE changing @current_class / @current_self_reg / @current_namespace
      effective_args = bind_call_arguments(call_node, def_node)
      real_args = def_node.args.reject { |a| a.name == "self" }

      param_map = Hash(String, String).new
      real_args.each_with_index do |arg, idx|
        mangled = "#{prefix}_#{arg.name}"
        param_map[arg.name] = mangled
        allocator.allocate_local(mangled)
        param_reg = allocator.get_local(mangled).not_nil!
        if idx < effective_args.size
          arg_expr = effective_args[idx]
          if inf_t = infer_expr_type(arg_expr)
            @var_types[mangled] = inf_t
          elsif r = arg.restriction
            @var_types[mangled] = normalize_type_name(r.to_s)
          end
          val_reg = compile_node(arg_expr, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, param_reg, val_reg, 0_u8)
          allocator.free_temp(val_reg)
        else
          if r = arg.restriction
            @var_types[mangled] = normalize_type_name(r.to_s)
          end
          instructions << Instruction.encode_load_nil(param_reg)
        end
      end

      target_cls : ClassInfo? = nil
      self_mod_path : Crystal::Path? = nil
      if call_node.obj
        recv_type = infer_expr_type(call_node.obj)
        cand_mod = recv_type || call_node.obj.to_s.gsub(/^::/, "")
        resolved_mod : String? = nil
        if @modules.has_key?(cand_mod) && !@classes.has_key?(cand_mod)
          resolved_mod = cand_mod
        elsif @modules.has_key?("Citrine::#{cand_mod}") && !@classes.has_key?("Citrine::#{cand_mod}")
          resolved_mod = "Citrine::#{cand_mod}"
        elsif (cur_ns = @current_namespace) && @modules.has_key?("#{cur_ns}::#{cand_mod}") && !@classes.has_key?("#{cur_ns}::#{cand_mod}")
          resolved_mod = "#{cur_ns}::#{cand_mod}"
        end

        if rmod = resolved_mod
          self_mod_path = Crystal::Path.new(rmod.split("::"))
          @current_namespace = rmod
        else
          self_var_name = "#{prefix}_self"
          allocator.allocate_local(self_var_name)
          sreg = allocator.get_local(self_var_name).not_nil!
          obj_reg = compile_node(call_node.obj.not_nil!, allocator, instructions, fn)
          instructions << Instruction.encode_abc(Opcode::Move, sreg, obj_reg, 0_u8)
          allocator.free_temp(obj_reg)
          @current_self_reg = sreg

          cls_name = recv_type.try(&.split("(").first.strip) || call_node.obj.to_s
          if target_cls = (@classes[cls_name]? || @classes[cls_name.split("::").last]?)
            @current_class = target_cls
            @current_namespace = target_cls.name
            @var_types[self_var_name] = target_cls.name
          end
        end
      elsif (cur_cls = @current_class) && (cur_sreg = @current_self_reg) && def_node.args.any? { |a| a.name == "self" }
        self_var_name = "#{prefix}_self"
        allocator.allocate_local(self_var_name)
        sreg = allocator.get_local(self_var_name).not_nil!
        instructions << Instruction.encode_abc(Opcode::Move, sreg, cur_sreg, 0_u8)
        @current_self_reg = sreg
        target_cls = cur_cls
        @current_namespace = cur_cls.name
        @var_types[self_var_name] = cur_cls.name
      elsif (cur_ns = @current_namespace) && @modules.has_key?(cur_ns)
        self_mod_path = Crystal::Path.new(cur_ns.split("::"))
      end

      @with_scopes.clear

      # Hygienically alpha-rename all local variables assigned inside def_node.body
      local_names = Set(String).new
      collect_def_locals(def_node.body, local_names)
      local_names.each do |lname|
        next if lname == "self" || param_map.has_key?(lname)
        param_map[lname] = "#{prefix}_#{lname}"
      end

      inliner = Inliner.new(param_map, self_var_name, target_cls, self_mod_path)
      transformed_body = def_node.body.clone.transform(inliner)

      inline_res_reg = allocator.alloc_temp
      instructions << Instruction.encode_load_nil(inline_res_reg)

      caller_inline_returns = @inline_return_scopes.dup
      inl_ret_scope = BreakScope.new(inline_res_reg, @unwind_stack.size)
      call_brk_scope = BreakScope.new(inline_res_reg, @unwind_stack.size)
      yctx = YieldContext.new(block, self_var_name, old_self_reg, old_class, call_brk_scope, caller_inline_returns, old_namespace, old_with_scopes)

      @inline_return_scopes.push(inl_ret_scope)
      @yield_contexts.push(yctx)

      body_ret_reg = compile_node(transformed_body, allocator, instructions, fn)
      instructions << Instruction.encode_abc(Opcode::Move, inline_res_reg, body_ret_reg, 0_u8)
      allocator.free_temp(body_ret_reg)

      @yield_contexts.pop
      @inline_return_scopes.pop

      end_pos = instructions.size
      inl_ret_scope.jumps.each do |j_idx|
        instructions[j_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - j_idx - 1).to_i16)
      end
      call_brk_scope.jumps.each do |b_idx|
        instructions[b_idx] = Instruction.encode_branch(Opcode::Jump, 0_u8, (end_pos - b_idx - 1).to_i16)
      end

      @current_self_reg = old_self_reg
      @current_class = old_class
      @current_namespace = old_namespace
      @with_scopes = old_with_scopes
      inline_res_reg
    end

    private def collect_free_vars(node : Crystal::ASTNode?, outer_allocator : RegisterAllocator, bound_vars : Set(String), result : Array(String))
      return unless node
      case node
      when Crystal::Var
        name = node.name
        if outer_allocator.get_local(name) && !bound_vars.includes?(name) && !result.includes?(name)
          result << name
        end
      when Crystal::Expressions
        node.expressions.each { |e| collect_free_vars(e, outer_allocator, bound_vars, result) }
      when Crystal::Call
        if obj = node.obj
          collect_free_vars(obj, outer_allocator, bound_vars, result)
        elsif outer_allocator.get_local(node.name) && node.args.empty? && node.block.nil? && !bound_vars.includes?(node.name) && !result.includes?(node.name)
          result << node.name
        end
        node.args.each { |a| collect_free_vars(a, outer_allocator, bound_vars, result) }
        if b = node.block
          inner_bound = bound_vars.dup
          b.args.each { |ba| inner_bound.add(ba.name) }
          collect_free_vars(b.body, outer_allocator, inner_bound, result)
        end
      when Crystal::Assign
        if node.target.is_a?(Crystal::Var)
          t_name = node.target.as(Crystal::Var).name
          if outer_allocator.get_local(t_name) && !bound_vars.includes?(t_name) && !result.includes?(t_name)
            result << t_name
          end
        else
          collect_free_vars(node.target, outer_allocator, bound_vars, result)
        end
        collect_free_vars(node.value, outer_allocator, bound_vars, result)
      when Crystal::OpAssign
        collect_free_vars(node.target, outer_allocator, bound_vars, result)
        collect_free_vars(node.value, outer_allocator, bound_vars, result)
      when Crystal::If
        collect_free_vars(node.cond, outer_allocator, bound_vars, result)
        collect_free_vars(node.then, outer_allocator, bound_vars, result)
        collect_free_vars(node.else, outer_allocator, bound_vars, result)
      when Crystal::Unless
        collect_free_vars(node.cond, outer_allocator, bound_vars, result)
        collect_free_vars(node.then, outer_allocator, bound_vars, result)
        collect_free_vars(node.else, outer_allocator, bound_vars, result)
      when Crystal::While
        collect_free_vars(node.cond, outer_allocator, bound_vars, result)
        collect_free_vars(node.body, outer_allocator, bound_vars, result)
      when Crystal::Until
        collect_free_vars(node.cond, outer_allocator, bound_vars, result)
        collect_free_vars(node.body, outer_allocator, bound_vars, result)
      when Crystal::BinaryOp
        collect_free_vars(node.left, outer_allocator, bound_vars, result)
        collect_free_vars(node.right, outer_allocator, bound_vars, result)
      when Crystal::ExceptionHandler
        collect_free_vars(node.body, outer_allocator, bound_vars, result)
        node.rescues.try(&.each do |r|
          r_bound = bound_vars.dup
          if rn = r.name
            r_bound << rn
          end
          collect_free_vars(r.body, outer_allocator, r_bound, result)
        end)
        collect_free_vars(node.else, outer_allocator, bound_vars, result)
        collect_free_vars(node.ensure, outer_allocator, bound_vars, result)
      when Crystal::Case
        collect_free_vars(node.cond, outer_allocator, bound_vars, result)
        node.whens.each { |w| collect_free_vars(w.body, outer_allocator, bound_vars, result) }
        collect_free_vars(node.else, outer_allocator, bound_vars, result)
      when Crystal::Not
        collect_free_vars(node.exp, outer_allocator, bound_vars, result)
      when Crystal::Return, Crystal::Break, Crystal::Next, Crystal::Splat
        collect_free_vars(node.exp, outer_allocator, bound_vars, result)
      when Crystal::IsA
        collect_free_vars(node.obj, outer_allocator, bound_vars, result)
      when Crystal::Cast, Crystal::NilableCast
        collect_free_vars(node.obj, outer_allocator, bound_vars, result)
      when Crystal::PointerOf
        collect_free_vars(node.exp, outer_allocator, bound_vars, result)
      when Crystal::ArrayLiteral, Crystal::TupleLiteral
        node.elements.each { |e| collect_free_vars(e, outer_allocator, bound_vars, result) }
      when Crystal::StringInterpolation
        node.expressions.each { |e| collect_free_vars(e, outer_allocator, bound_vars, result) }
      when Crystal::RangeLiteral
        collect_free_vars(node.from, outer_allocator, bound_vars, result)
        collect_free_vars(node.to, outer_allocator, bound_vars, result)
      when Crystal::HashLiteral
        node.entries.each { |en| collect_free_vars(en.key, outer_allocator, bound_vars, result); collect_free_vars(en.value, outer_allocator, bound_vars, result) }
      when Crystal::NamedTupleLiteral
        node.entries.each { |en| collect_free_vars(en.value, outer_allocator, bound_vars, result) }
      when Crystal::MultiAssign
        node.targets.each { |t| collect_free_vars(t, outer_allocator, bound_vars, result) }
        node.values.each { |v| collect_free_vars(v, outer_allocator, bound_vars, result) }
      when Crystal::ProcLiteral
        p_bound = bound_vars.dup
        node.def.args.each { |a| p_bound << a.name }
        collect_free_vars(node.def.body, outer_allocator, p_bound, result)
      when Crystal::ProcPointer
        collect_free_vars(node.obj, outer_allocator, bound_vars, result)
      end
    end
  end
end
