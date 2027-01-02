require "compiler/crystal/syntax"
require "./opcode"
require "./register_alloc"
require "./source_map"
require "./budget_checker"
require "./optimizer"
require "./stdlib_prelude"
require "../ast/types"
require "../runtime/memory_map"
require "../parser/dsl_parser"
require "../parser/error"
require "../mips/assembler"
require "./c_abi_compiler"
require "./bytecode_compiler/types"
require "./bytecode_compiler/c_abi_layout"
require "./bytecode_compiler/native_call_helpers"
require "./bytecode_compiler/type_inference"
require "./bytecode_compiler/inliner"
require "./bytecode_compiler/member_extractor"
require "./bytecode_compiler/context_validator"
require "./bytecode_compiler/control_flow"
require "./bytecode_compiler/concurrency_call_compiler"
require "./bytecode_compiler/controller_call_compiler"
require "./bytecode_compiler/peripheral_call_compiler"
require "./bytecode_compiler/range_and_numeric_iterators"
require "./bytecode_compiler/collection_call_compiler"
require "./bytecode_compiler/enumerable_call_compiler"
require "./bytecode_compiler/memory_call_compiler"
require "./bytecode_compiler/string_call_compiler"
require "./bytecode_compiler/oop_call_compiler"
require "./bytecode_compiler/call_compiler"
require "./bytecode_compiler/strings_and_types"
require "./bytecode_compiler/generics_compiler"
require "./bytecode_compiler/closure_compiler"
require "./bytecode_compiler/exception_compiler"
require "./bytecode_compiler/node_compiler"
require "./bytecode_compiler/serializer"

module Citrine
  class BytecodeCompiler
    MAGIC           = "CBC2"
    CLASS_PROP_BASE = Runtime::MemoryMap::CLASS_PROP_BASE

    getter source_map : SourceMap
    getter constants : Array(ConstValue)
    getter strings : Array(String)
    getter functions : Array(CompiledFunction)
    getter function_indices : Hash(String, Int32) = Hash(String, Int32).new
    getter instance_method_names : Set(String) = Set(String).new
    getter filename : String?
    getter diagnostics : Array(String) = [] of String
    property release_mode : Bool = false
    property opt_level : Int32 = 1
    property allow_struct_escape : Bool = true
    property class_prop_base : UInt32 = CLASS_PROP_BASE

    getter classes : Hash(String, ClassInfo) = Hash(String, ClassInfo).new
    getter modules : Hash(String, ModuleInfo) = Hash(String, ModuleInfo).new
    getter canonical_def_indices : Hash(Tuple(Bool, String, String, UInt64), Int32) = Hash(Tuple(Bool, String, String, UInt64), Int32).new
    getter class_prop_offsets : Hash(String, Int32) = Hash(String, Int32).new
    getter class_var_types : Hash(String, String) = Hash(String, String).new
    property current_class : ClassInfo? = nil
    property current_self_reg : UInt8? = nil
    property current_method_name : String? = nil
    property current_method_arg_names : Array(String) = [] of String
    property current_namespace : String? = nil
    property program_defs : Hash(String, Crystal::Def) = Hash(String, Crystal::Def).new
    property program_constants : Hash(String, Crystal::ASTNode) = Hash(String, Crystal::ASTNode).new
    @compiling_functions : Bool = false
    property var_types : Hash(String, String) = Hash(String, String).new
    getter enums : Hash(String, Hash(String, Int64)) = Hash(String, Hash(String, Int64)).new
    property inline_counter : Int32 = 0
    property prev_def_counter : Int32 = 0
    property break_scopes : Array(BreakScope) = [] of BreakScope
    property next_scopes : Array(NextScope) = [] of NextScope
    property inline_return_scopes : Array(BreakScope) = [] of BreakScope
    property yield_contexts : Array(YieldContext) = [] of YieldContext
    property with_scopes : Array(WithScopeEntry) = [] of WithScopeEntry
    property unwind_stack : Array(UnwindEntry) = [] of UnwindEntry
    property boxed_vars : Set(String) = Set(String).new
    property allocated_boxes : Set(String) = Set(String).new
    property main_loop_exit_jumps : Array(Array(Int32)) = [] of Array(Int32)
    property active_loop_context : String? = nil
    property in_main_loop : Bool = false
    property program : ParsedProgram? = nil

    def initialize(@filename : String? = nil)
      @source_map = SourceMap.new
      @constants = [] of ConstValue
      @strings = [] of String
      @functions = [] of CompiledFunction
      @release_mode = false
      @opt_level = 1
    end

    def compile(program : ParsedProgram) : Bytes
      @program = program
      strip_debug_nodes(program) if @release_mode

      @program_defs = Hash(String, Crystal::Def).new
      @prev_def_counter = 0
      top_defs_source = program.all_defs.empty? ? program.defs.to_a : program.all_defs
      top_defs_source.each do |(dname, dnode)|
        extra_args = [] of Crystal::Arg
        if (ds_arg = dnode.double_splat) && !ds_arg.name.empty? && !dnode.args.any? { |a| a.name == ds_arg.name }
          extra_args << Crystal::Arg.new(ds_arg.name, default_value: Crystal::NamedTupleLiteral.new([] of Crystal::NamedTupleLiteral::Entry))
        end
        if (barg = dnode.block_arg) && !barg.name.empty? && !dnode.args.any? { |a| a.name == barg.name }
          extra_args << Crystal::Arg.new(barg.name, restriction: barg.restriction)
        end
        norm_def = if extra_args.empty?
                     dnode
                   else
                     Crystal::Def.new(
                       dnode.name,
                       dnode.args + extra_args,
                       dnode.body,
                       receiver: dnode.receiver,
                       block_arg: dnode.block_arg,
                       return_type: dnode.return_type,
                       free_vars: dnode.free_vars,
                       splat_index: dnode.splat_index,
                       double_splat: dnode.double_splat
                     )
                   end
        norm_def = archive_and_rewrite_previous_def(dname, norm_def, @program_defs[dname]?, is_instance: false)
        register_overloaded_def(dname, norm_def.args, norm_def)
      end
      @program_constants = program.constants.dup
      @diagnostics.clear
      @functions.clear
      @function_indices.clear
      @canonical_def_indices.clear
      @instance_method_names.clear
      @classes.clear
      @modules.clear
      @enums.clear
      @class_prop_offsets.clear
      @class_var_types.clear
      @var_types.clear
      @break_scopes.clear
      @next_scopes.clear
      @inline_return_scopes.clear
      @yield_contexts.clear
      @with_scopes.clear
      @unwind_stack.clear
      @boxed_vars.clear
      @allocated_boxes.clear
      @main_loop_exit_jumps.clear
      @compiling_functions = false

      program.constants.each do |cname, cnode|
        if inf = infer_expr_type(cnode)
          @var_types[cname] = inf
        end
      end

      # 0. Process enums (constants + custom instance & class methods defined inside `enum`)
      program.enums.each do |ename, edef|
        member_map = Hash(String, Int64).new
        curr_val = 0_i64
        edef.members.each do |raw_m|
          m = raw_m
          while m.is_a?(Crystal::VisibilityModifier)
            m = m.exp
          end
          if m.is_a?(Crystal::Arg)
            if def_val = m.default_value
              if def_val.is_a?(Crystal::NumberLiteral)
                clean_str = def_val.value.gsub("_", "")
                curr_val = if clean_str.starts_with?("0x") || clean_str.starts_with?("0X")
                             clean_str[2..-1].to_i64?(16) || curr_val
                           else
                             clean_str.to_i64? || curr_val
                           end
              else
                old_ns = @current_namespace
                @current_namespace = ename.includes?("::") ? ename.split("::")[0...-1].join("::") : nil
                if cv = eval_constant_ast(def_val)
                  curr_val = cv.int_val.to_i64
                end
                @current_namespace = old_ns
              end
            end
            member_map[m.name] = curr_val
            curr_val += 1_i64
          elsif m.is_a?(Crystal::Def)
            if m.receiver.try(&.to_s) == "self"
              register_overloaded_def("#{ename}.#{m.name}", m.args, m)
            else
              register_overloaded_def("#{ename}##{m.name}", m.args, m)
            end
          end
        end
        @enums[ename] = member_map
      end

      # Propagate `alias Foo = Ns::Bar` enum aliases (including inside `lib` blocks) into `@enums`
      2.times do
        program.type_aliases.each do |aname, aval|
          next if @enums.has_key?(aname)
          t_str = aval.to_s.strip.gsub(/^::/, "")
          if emap = (@enums[t_str]? || @enums[t_str.split("::").last]?)
            @enums[aname] = emap
          end
        end
      end

      # 0b. Prepare C-ABI libraries, compile @[Link] C/C++ sources, and compute MIPS O32 struct/union layouts
      prepare_c_abi!(program)

      # 1. Process modules & transitive module inclusions
      program.modules.each_with_index do |(mod_name, mod_node), idx|
        mod_info = ModuleInfo.new((idx + 500).to_u32, mod_name)
        @modules[mod_name] = mod_info
        extract_module_members(mod_node, mod_name, mod_info)
      end

      program.modules.each do |(mod_name, mod_node)|
        if mod_info = @modules[mod_name]?
          body = mod_node.body
          nodes = body.is_a?(Crystal::Expressions) ? body.expressions : [body]
          nodes.each do |raw_child|
            child = raw_child
            while child.is_a?(Crystal::VisibilityModifier)
              child = child.exp
            end
            inc_ast = if child.is_a?(Crystal::Include) || child.is_a?(Crystal::Extend)
                        child.name
                      elsif child.is_a?(Crystal::Call) && (child.name == "include" || child.name == "extend") && child.args.size > 0
                        child.args[0]
                      else
                        nil
                      end
            inc_name = inc_ast ? resolve_included_module_name(inc_ast) : nil
            if inc_name && (inc_mod = @modules[inc_name]?)
              mod_info.included_module_ids << inc_mod.module_id
              mod_info.included_module_ids.concat(inc_mod.included_module_ids)
              mod_info.included_module_ids.uniq!
              mod_info.method_missing_macro ||= inc_mod.method_missing_macro
              inc_mod.methods.each do |m_name, m_def|
                mod_info.methods[m_name] ||= m_def
              end
            end
          end
        end
      end

      # 2. Lazy stdlib prelude, monomorphized user generics, and topological class extraction
      ensure_builtin_exception_class(program)
      instantiate_program_generics(program)
      program.structs.keys.to_a.each do |cls_name|
        ensure_class_extracted(cls_name, program)
      end
      if div0_cls = (@classes["DivisionByZeroError"]? || @classes["Exception"]?)
        add_string("citrine:div0_cid:#{div0_cls.class_id}")
      end

      # 3. Inherit superclass methods across multi-level class hierarchies
      @classes.each do |cls_name, cls_info|
        anc_name = cls_info.superclass_name
        seen_anc = Set(String).new
        while anc_name && !seen_anc.includes?(anc_name)
          seen_anc << anc_name
          if sc_info = @classes[anc_name]?
            sc_info.methods.each do |m_name, m_def|
              unless cls_info.methods.has_key?(m_name)
                cls_info.methods[m_name] = m_def
                fn_name = "#{cls_name}##{m_name}"
                conv_args = m_def.args.reject { |a| a.name == "self" }
                register_overloaded_def(fn_name, conv_args, m_def)
              end
            end
            sc_info.method_return_types.each do |m_name, r_t|
              cls_info.method_return_types[m_name] ||= r_t
            end
            cls_info.method_missing_macro ||= sc_info.method_missing_macro
            anc_name = sc_info.superclass_name
          else
            break
          end
        end
      end

      # 3a. Synthesize forwarding methods for `delegate m1, m2, to: target`
      @classes.each_value { |ci| resolve_class_delegates!(ci) }

      # 3b. Infer @ivar field types and method return types across the program AST
      infer_program_types(program)

      # 4. Pre-register all function signatures in @functions so recursive and forward calls resolve,
      # deduplicating alias keys (e.g. `Mod.fn` vs `Mod::fn` or overload aliases) that target the exact
      # same AST `Crystal::Def` in the exact same class/module scope.
      @compiling_functions = true
      primary_defs = [] of Tuple(String, Crystal::Def)
      @program_defs.each do |name, def_node|
        next if (fvs = def_node.free_vars) && !fvs.empty?
        cid = canonical_def_identity(name, def_node)
        if existing_idx = @canonical_def_indices[cid]?
          @function_indices[name] = existing_idx
          next
        end
        raw_args = def_node.args.map(&.name)
        argc = if name.includes?("#") && (raw_args.empty? || raw_args.first != "self")
                 (raw_args.size + 1).to_u8
               else
                 raw_args.size.to_u8
               end
        idx = register_compiled_function(CompiledFunction.new(name, argc))
        @canonical_def_indices[cid] = idx
        primary_defs << {name, def_node}
      end

      # 5. Compile unique canonical helper functions / methods
      primary_defs.each do |(name, def_node)|
        compile_function(def_node, name)
      end

      # 6. Compile main function
      main_fn = CompiledFunction.new("__main__", 0_u8)
      allocator = RegisterAllocator.new
      fn_instructions = [] of Instruction
      @boxed_vars = Set(String).new
      @allocated_boxes = Set(String).new
      main_cands = Set(String).new
      program.top_level_nodes.each { |n| scan_boxed_locals(n, main_cands, @boxed_vars) }
      @boxed_vars.each { |bv| ensure_var_boxed_in_frame(bv, allocator, fn_instructions) }

      compile_static_cvar_initializers(program, allocator, fn_instructions, main_fn)

      program.top_level_nodes.each do |node|
        top_reg = compile_node(node, allocator, fn_instructions, main_fn)
        allocator.free_temp(top_reg)
      end

      ret_reg = allocator.alloc_temp
      fn_instructions << Instruction.encode_load_nil(ret_reg)
      fn_instructions << Instruction.encode_ab_imm(Opcode::Return, ret_reg, 0_u16)
      main_fn.num_registers = allocator.max_registers
      main_fn.instructions = fn_instructions
      register_compiled_function(main_fn)

      # 6b. Prune unreachable stdlib prelude methods before optimization and serialization
      prune_unreachable_stdlib_functions!

      # 6c. Emit finalized C-ABI imports, exports, callback signatures, and linked .o/.a paths into .cbc strings
      emit_c_abi_cbc_metadata!(program)

      # 7. Run Bytecode Optimizer Passes
      effective_opt_level = @release_mode ? 2 : @opt_level
      if effective_opt_level > 0
        optimizer = BytecodeOptimizer.new(@constants, effective_opt_level)
        @functions.each do |fn|
          fn.instructions = optimizer.optimize(fn.instructions)
        end
      end

      # 8. Assemble binary bytecode (.cbc)
      serialize_bytecode
    end

    private def compile_static_cvar_initializers(
      program : ParsedProgram,
      allocator : RegisterAllocator,
      fn_instructions : Array(Instruction),
      main_fn : CompiledFunction,
    )
      seen_cvar_bodies = Set(UInt64).new
      emit_body_cvars = ->(scope_name : String, cls_info : ClassInfo?, body : Crystal::ASTNode) {
        return if seen_cvar_bodies.includes?(body.object_id)
        seen_cvar_bodies << body.object_id
        nodes = body.is_a?(Crystal::Expressions) ? body.expressions : [body]
        old_class = @current_class
        old_ns = @current_namespace
        @current_class = cls_info
        @current_namespace = scope_name
        nodes.each do |raw_child|
          child = raw_child
          while child.is_a?(Crystal::VisibilityModifier)
            child = child.exp
          end
          if child.is_a?(Crystal::Assign) && child.target.is_a?(Crystal::ClassVar)
            cv_reg = compile_node(child, allocator, fn_instructions, main_fn)
            allocator.free_temp(cv_reg)
          elsif child.is_a?(Crystal::TypeDeclaration) && child.var.is_a?(Crystal::ClassVar) && child.value
            cv_reg = compile_node(Crystal::Assign.new(child.var, child.value.not_nil!), allocator, fn_instructions, main_fn)
            allocator.free_temp(cv_reg)
          elsif child.is_a?(Crystal::Call) && child.obj.nil? &&
                ["class_property", "class_getter", "class_setter", "class_property?", "class_getter?", "class_property!", "class_getter!"].includes?(child.name)
            child.args.each do |prop_arg|
              case prop_arg
              when Crystal::TypeDeclaration
                if dv = prop_arg.value
                  cvar_n = "@@#{prop_arg.var.to_s.gsub(/^@@?/, "")}"
                  cv_reg = compile_node(Crystal::Assign.new(Crystal::ClassVar.new(cvar_n), dv), allocator, fn_instructions, main_fn)
                  allocator.free_temp(cv_reg)
                end
              when Crystal::Assign
                cvar_n = "@@#{prop_arg.target.to_s.gsub(/^@@?/, "")}"
                cv_reg = compile_node(Crystal::Assign.new(Crystal::ClassVar.new(cvar_n), prop_arg.value), allocator, fn_instructions, main_fn)
                allocator.free_temp(cv_reg)
              end
            end
          end
        end
        @current_class = old_class
        @current_namespace = old_ns
      }

      program.structs.each { |cls_name, cls_node| emit_body_cvars.call(cls_name, @classes[cls_name]?, cls_node.body) }
      program.modules.each { |mod_name, mod_node| emit_body_cvars.call(mod_name, nil, mod_node.body) }
    end

    def canonical_def_identity(registered_name : String, def_node : Crystal::Def) : Tuple(Bool, String, String, UInt64)
      if registered_name.includes?("#")
        parts = registered_name.split("#")
        {true, parts[0], parts[1].split("$").first, def_node.object_id}
      elsif registered_name.includes?(".")
        parts = registered_name.split(".")
        {false, parts[0], parts[1].split("$").first, def_node.object_id}
      elsif registered_name.includes?("::")
        parts = registered_name.split("::")
        {false, parts[0...-1].join("::"), parts.last.split("$").first, def_node.object_id}
      else
        {false, "", registered_name.split("$").first, def_node.object_id}
      end
    end

    def register_compiled_function(fn : CompiledFunction) : Int32
      idx = @functions.size
      @functions << fn
      @function_indices[fn.name] ||= idx
      if hash_pos = fn.name.index('#')
        @instance_method_names << fn.name[(hash_pos + 1)..-1].split('$').first
      end
      idx
    end

    private def compile_function(node : Crystal::Def, registered_name : String = node.name)
      is_instance_method = registered_name.includes?("#")
      raw_args = node.args.map(&.name)
      arg_names = if is_instance_method && (raw_args.empty? || raw_args.first != "self")
                    ["self"] + raw_args
                  else
                    raw_args
                  end

      fn = if existing_idx = @function_indices[registered_name]?
             @functions[existing_idx]
           else
             new_fn = CompiledFunction.new(registered_name, arg_names.size.to_u8)
             register_compiled_function(new_fn)
             new_fn
           end

      allocator = RegisterAllocator.new(arg_names)
      instructions = [] of Instruction

      arg_names.each_with_index do |name, idx|
        @source_map.record_register(registered_name, idx, name)
      end

      old_class = @current_class
      old_self = @current_self_reg
      old_method = @current_method_name
      old_method_args = @current_method_arg_names
      old_namespace = @current_namespace
      old_var_types = @var_types.dup
      old_breaks = @break_scopes
      old_nexts = @next_scopes
      old_inl_rets = @inline_return_scopes
      old_yields = @yield_contexts
      old_withs = @with_scopes
      old_unwinds = @unwind_stack
      old_boxed = @boxed_vars
      old_alloc_boxes = @allocated_boxes
      @break_scopes = [] of BreakScope
      @next_scopes = [] of NextScope
      @inline_return_scopes = [] of BreakScope
      @yield_contexts = [] of YieldContext
      @with_scopes = [] of WithScopeEntry
      @unwind_stack = [] of UnwindEntry
      @boxed_vars = Set(String).new
      @allocated_boxes = Set(String).new
      @current_method_arg_names = raw_args.reject { |a| a == "self" }
      @var_types.clear

      cand_locals = Set(String).new(@current_method_arg_names)
      scan_boxed_locals(node.body, cand_locals, @boxed_vars)

      if (ds_p = node.double_splat) && !ds_p.name.empty?
        @var_types[ds_p.name] = "NamedTuple"
      end

      node.args.each do |arg|
        if r = arg.restriction
          @var_types[arg.name] = normalize_type_name(r.to_s)
        elsif dv = arg.default_value
          if inf = infer_expr_type(dv)
            @var_types[arg.name] = inf
          end
        end
        if @boxed_vars.includes?(arg.name) && !@allocated_boxes.includes?(arg.name)
          if param_reg = allocator.get_local(arg.name)
            box_r = emit_native_call(NativeId::BoxNew, [param_reg], allocator, instructions)
            instructions << Instruction.encode_abc(Opcode::Move, param_reg, box_r, 0_u8)
            allocator.free_temp(box_r)
            @allocated_boxes << arg.name
          end
        end
      end
      @boxed_vars.each do |bv|
        ensure_var_boxed_in_frame(bv, allocator, instructions)
      end

      if registered_name.includes?("#")
        parts = registered_name.split("#")
        @current_class = @classes[parts[0]]?
        @current_self_reg = 0_u8
        @current_method_name = parts[1].split("$").first
        @current_namespace = parts[0]
        @var_types["self"] = parts[0]
      elsif registered_name.includes?(".")
        parts = registered_name.split(".")
        @current_class = @classes[parts[0]]?
        @current_method_name = parts[1].split("$").first
        @current_namespace = parts[0]
      elsif registered_name.includes?("::")
        parts = registered_name.split("::")
        ns_part = parts[0...-1].join("::")
        @current_class = @classes[ns_part]?
        @current_method_name = parts.last.split("$").first
        @current_namespace = ns_part
      else
        @current_method_name = registered_name.split("$").first
        @current_namespace = nil
      end

      ret_reg = compile_node(node.body, allocator, instructions, fn)
      unless instructions.last?.try(&.opcode) == Opcode::Return
        instructions << Instruction.encode_ab_imm(Opcode::Return, ret_reg, 0_u16)
      end

      @current_class = old_class
      @current_self_reg = old_self
      @current_method_name = old_method
      @current_method_arg_names = old_method_args
      @current_namespace = old_namespace
      @var_types = old_var_types
      @break_scopes = old_breaks
      @next_scopes = old_nexts
      @inline_return_scopes = old_inl_rets
      @yield_contexts = old_yields
      @with_scopes = old_withs
      @unwind_stack = old_unwinds
      @boxed_vars = old_boxed
      @allocated_boxes = old_alloc_boxes

      fn.num_registers = allocator.max_registers
      fn.instructions = instructions
    end
  end
end
