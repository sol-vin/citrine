# =============================================================================
# Wavellite In-Browser WebAssembly Crystal Compiler, Formatter & LLD Driver
# =============================================================================
# Cross-compiled with `sol-vin/crystal@wasm32-emscripten` into `wavellite_compiler.wasm`.
# Embeds `Crystal::Compiler`, `Crystal.format`, `Crystal::VirtualFS` (`stdlib_vfs.zip`),
# LLVM 24 `WebAssembly` backend, and in-process `lld::wasm::link` (`wasm-ld`).
# Zero external executables (`crystal`, `emcc`, `wasm-ld`, `pkg-config`) are ever called.
# =============================================================================

require "log"
require "json"
require "file_utils"
require "ecr/processor"
require "compiler/requires"

struct Exception::CallStack
  def self.setup_crash_handler : Nil
  end
end

module Crystal::System::Signal
  def self.setup_default_handlers : Nil
  end
end

{% if flag?(:wasm) %}
  # Emscripten MEMFS inside an isolated WebWorker requires no OS file locks or chmod/chown syscalls.
  module Crystal::System::FileDescriptor
    private def system_lock(blocking : Bool, exclusive : Bool) : Nil
    end

    private def system_unlock : Nil
    end
  end

  module Crystal::System::File
    def self.chmod(path, mode) : Nil
    end

    def self.chown(path, uid : Int, gid : Int, follow_symlinks) : Nil
    end

    private def system_chown(uid : Int, gid : Int) : Nil
    end
  end

  module Crystal::System::Path
    def self.home : String
      ENV["HOME"]? || "/home/web_user"
    end
  end

  struct Crystal::System::Process
    def self.times
      ::Process::Tms.new(0.0, 0.0, 0.0, 0.0)
    end
  end

  class ::Process::Status
    def exit_reason : ExitReason
      ExitReason::Normal
    end
  end
{% end %}

module Crystal::Config
  def self.linux_runtime_libc : String
    "musl"
  end
end

module Crystal::CrystalLibraryPath
  def self.default_paths : Array(String)
    paths = ENV.fetch("CRYSTAL_LIBRARY_PATH", "").split(Process::PATH_DELIMITER, remove_empty: true)
    CrystalPath.expand_paths(paths)
    paths
  end

  def self.paths : Array(String)
    default_paths
  end
end

class Crystal::Compiler
  private def run_dsymutil(filename) : Nil
  end

  private def expand_lib_flags(lib_flags)
    lib_flags.gsub(/`.*?`/, "")
  end
end

class Crystal::Program
  private def pkg_config(mod, static = false) : String?
    nil
  end

  def macro_run(filename, args) : Process::Result
    norm = filename.gsub('\\', '/')
    if norm.ends_with?("/ecr/process.cr") || norm == "ecr/process.cr"
      if args.size < 2
        return Process::Result.new(Process::Status[1], "", "ecr/process requires filename and buffer_name")
      end
      begin
        rendered = ECR.process_file(args[0], args[1]) + "\n"
        return Process::Result.new(Process::Status[0], rendered, "")
      rescue ex : Exception
        return Process::Result.new(Process::Status[1], "", ex.message || "ECR processing error")
      end
    end

    Process::Result.new(
      Process::Status[1],
      "",
      "Macro `run(#{filename.inspect})` cannot spawn external OS subprocesses inside the in-browser WebAssembly compiler sandbox."
    )
  end
end

struct Crystal::CrystalPath
  def find(filename, relative_to = nil) : Array(String)
    WavelliteEmbeddedCompiler.check_cancel!
    res = previous_def(filename, relative_to)
    cnt = WavelliteEmbeddedCompiler.inc_files_resolved!(res.size)
    WavelliteEmbeddedCompiler.emit_subprogress("#{cnt} source files loaded", cnt, 0)
    res
  end
end

class Crystal::ProgressTracker
  def stage(name, &)
    WavelliteEmbeddedCompiler.check_cancel!
    WavelliteEmbeddedCompiler.on_stage_enter(@current_stage, STAGES, name)
    res = previous_def(name) do
      yield
    end
    WavelliteEmbeddedCompiler.check_cancel!
    res
  end

  def stage_progress=(val)
    previous_def(val)
    WavelliteEmbeddedCompiler.check_cancel!
    if tot = @stage_progress_total
      if tot > 0 && val.is_a?(Int32)
        cached = WavelliteEmbeddedCompiler.cached_units
        compiled = val - cached
        compiled = 0 if compiled < 0
        force = (val == tot) || (val == 1)
        detail = "#{val}/#{tot} modules (#{cached} cached, #{compiled} compiled)"
        WavelliteEmbeddedCompiler.emit_subprogress(detail, val, tot, force: force)
      end
    end
  end
end

class Crystal::MainVisitor
  def visit(node : Call)
    if WavelliteEmbeddedCompiler.tick_semantic_call!
      WavelliteEmbeddedCompiler.check_cancel!
      calls_k = WavelliteEmbeddedCompiler.semantic_calls // 1000
      WavelliteEmbeddedCompiler.emit_subprogress("analyzing call graph (#{calls_k}k dispatches)")
    end
    previous_def(node)
  end
end

class Crystal::CodeGenVisitor
  def target_def_fun(target_def, self_type, *, direct_call = false)
    if WavelliteEmbeddedCompiler.tick_codegen_fun!
      WavelliteEmbeddedCompiler.check_cancel!
      WavelliteEmbeddedCompiler.emit_subprogress("emitting LLVM IR (#{WavelliteEmbeddedCompiler.codegen_funs} functions)")
    end
    previous_def(target_def, self_type, direct_call: direct_call)
  end

  {% if flag?(:wasm) %}
    # Iterative worklist for non-closure function body emission so Stage 12 (`Codegen (crystal)`)
    # stays at O(single-AST-depth) instead of recursing O(call-graph-depth) across browser V8's
    # ~1 MB WebWorker native execution call stack.
    private record DeferredFunBody,
      mangled_name : String,
      target_def : Def,
      self_type : Type,
      fun_module_info : ModuleInfo,
      typed_fun : LLVMTypedFunction,
      args : Array(Arg),
      available_externally : Bool

    @wavellite_codegen_depth : Int32 = 0
    @wavellite_deferred_bodies : Deque(DeferredFunBody)? = nil

    private def wavellite_deferred_queue : Deque(DeferredFunBody)
      @wavellite_deferred_bodies ||= Deque(DeferredFunBody).new
    end

    def codegen_fun(mangled_name, target_def, self_type, is_exported_fun = false, fun_module_info = type_module(self_type), is_fun_literal = false, is_closure = false, available_externally = false)
      can_defer = !is_closure && !is_fun_literal && !is_exported_fun && !target_def.is_a?(External)
      if can_defer && @wavellite_codegen_depth > 0
        old_position = insert_block
        old_llvm_mod = @llvm_mod
        old_llvm_context = @llvm_context
        old_llvm_typer = @llvm_typer
        old_builder = self.builder
        old_debug_location = @current_debug_location
        old_fun = context.fun

        typed_res = with_cloned_context do
          context.type = self_type
          context.vars = LLVMVars.new
          context.block_context = nil
          context.proc_literal_counts = cross_module_inlinable_def?(target_def) ? Hash(UInt64, Int32).new(0) : nil

          @llvm_mod = fun_module_info.mod
          @llvm_context = @llvm_mod.context
          @llvm_typer = fun_module_info.typer
          @builder = fun_module_info.builder

          args = codegen_fun_signature(mangled_name, target_def, self_type, false, false)
          if available_externally
            context.fun.linkage = LLVM::Linkage::AvailableExternally
          end
          tf = LLVMTypedFunction.new(context.fun_type, context.fun)
          wavellite_deferred_queue << DeferredFunBody.new(mangled_name, target_def, self_type, fun_module_info, tf, args, available_externally)
          tf
        end

        @last = llvm_nil
        @llvm_mod = old_llvm_mod
        @llvm_context = old_llvm_context
        @llvm_typer = old_llvm_typer
        @builder = old_builder
        position_at_end old_position

        if @debug.line_numbers?
          if old_debug_location
            new_fun = context.fun
            context.fun = old_fun
            set_current_debug_location(old_debug_location)
            context.fun = new_fun
          else
            clear_current_debug_location
          end
        end

        return typed_res
      end

      @wavellite_codegen_depth += 1
      res = begin
        previous_def(mangled_name, target_def, self_type, is_exported_fun, fun_module_info, is_fun_literal, is_closure, available_externally)
      ensure
        @wavellite_codegen_depth -= 1
      end

      if @wavellite_codegen_depth == 0
        wavellite_drain_deferred_bodies!
      end
      res
    end

    private def wavellite_drain_deferred_bodies! : Nil
      q = @wavellite_deferred_bodies
      return unless q && !q.empty?

      saved_last = @last
      saved_sret = @sret_value
      @wavellite_codegen_depth += 1
      begin
        while job = q.shift?
          wavellite_emit_deferred_body(job)
        end
      ensure
        @wavellite_codegen_depth -= 1
        @last = saved_last
        @sret_value = saved_sret
      end
    end

    private def wavellite_emit_deferred_body(job : DeferredFunBody) : Nil
      mangled_name = job.mangled_name
      target_def = job.target_def
      self_type = job.self_type
      fun_module_info = job.fun_module_info
      args = job.args

      old_position = insert_block
      old_entry_block = @entry_block
      old_alloca_block = @alloca_block
      old_ensure_exception_handlers = @ensure_exception_handlers
      old_rescue_block = @rescue_block
      old_catch_pad = @catch_pad
      old_llvm_mod = @llvm_mod
      old_llvm_context = @llvm_context
      old_llvm_typer = @llvm_typer
      old_builder = self.builder
      old_debug_location = @current_debug_location
      old_fun = context.fun
      old_needs_value = @needs_value

      with_cloned_context do
        context.type = self_type
        context.vars = LLVMVars.new
        context.block_context = nil
        context.proc_literal_counts = cross_module_inlinable_def?(target_def) ? Hash(UInt64, Int32).new(0) : nil
        context.fun = job.typed_fun.func
        context.fun_type = job.typed_fun.type
        if job.available_externally
          context.fun.linkage = LLVM::Linkage::AvailableExternally
        end

        @llvm_mod = fun_module_info.mod
        @llvm_context = @llvm_mod.context
        @llvm_typer = fun_module_info.typer
        @builder = fun_module_info.builder

        @ensure_exception_handlers = nil
        @rescue_block = nil
        @catch_pad = nil
        @needs_value = true

        if @debug.variables?
          context.fun_debug_params.clear
          if context.fun
            context.add_fun_debug_param(get_debug_type(target_def.type))
            args.each do |arg|
              context.add_fun_debug_param(get_debug_type(arg.type))
            end
          end
        end

        emit_def_debug_metadata target_def unless @debug.none?
        set_current_debug_location target_def if @debug.line_numbers?

        uw_table_kind = @program.codegen_target.aarch64? ? LLVM::UWTableKind::Sync : LLVM::UWTableKind::Async
        context.fun.add_attribute_at(LLVM::AttributeIndex::FunctionIndex, enum_attribute(:uw_table, uw_table_kind.to_u64))

        if @frame_pointers.always?
          context.fun.add_attribute_at(LLVM::AttributeIndex::FunctionIndex, string_attribute("frame-pointer", "all"))
        elsif @program.codegen_target.macos? || @program.codegen_target.solaris?
          context.fun.add_attribute_at(LLVM::AttributeIndex::FunctionIndex, string_attribute("frame-pointer", "all"))
        elsif @frame_pointers.non_leaf?
          context.fun.add_attribute_at(LLVM::AttributeIndex::FunctionIndex, string_attribute("frame-pointer", "non-leaf"))
        end

        if location = target_def.location.try(&.expanded_location)
          context.fun.add_attribute_at(LLVM::AttributeIndex::FunctionIndex, string_attribute("crystal-def", "#{location} #{target_def.name}"))
        else
          context.fun.add_attribute_at(LLVM::AttributeIndex::FunctionIndex, string_attribute("crystal-def", mangled_name))
        end

        new_entry_block
        context.reset_closure

        if self_type.passed_as_self?
          context.vars["self"] = LLVMVar.new(context.fun.params.first, self_type, true)
        end

        set_current_debug_location target_def if @debug.line_numbers?
        alloca_vars target_def.vars, target_def, args, context.closure_parent_context

        create_local_copy_of_fun_args(target_def, self_type, args, false, false)

        if @debug.variables? && !target_def.naked?
          in_alloca_block do
            location = target_def.location
            context.vars.each do |name, var|
              next if var.debug_variable_created

              if name == "self"
                declare_debug_for_function_argument(name, var.type, 1, var.pointer, location)
              elsif args.none? { |arg| arg.name == name }
                declare_variable(name, var.type, var.pointer, location, alloca_block)
              end
            end
          end
        end

        context.return_type = target_def.type?
        context.return_phi = nil

        body = target_def.body
        if body.is_a?(Primitive)
          primitive_params = context.fun.params.to_a
          if args.first.type.is_a?(PrimitiveType)
            primitive_params[0] = load(llvm_type(args.first.type), primitive_params[0])
          end
          codegen_primitive(nil, body, target_def, primitive_params)
        else
          accept target_def.body
        end

        set_epilogue_debug_location target_def.body if @debug.line_numbers?
        codegen_return target_def.body.type?, target_def

        br_from_alloca_to_entry
      end

      @last = llvm_nil
      @llvm_mod = old_llvm_mod
      @llvm_context = old_llvm_context
      @llvm_typer = old_llvm_typer
      @builder = old_builder
      position_at_end old_position

      @ensure_exception_handlers = old_ensure_exception_handlers
      @rescue_block = old_rescue_block
      @catch_pad = old_catch_pad
      @entry_block = old_entry_block
      @alloca_block = old_alloca_block
      @needs_value = old_needs_value

      if @debug.line_numbers?
        if old_debug_location
          new_fun = context.fun
          context.fun = old_fun
          set_current_debug_location(old_debug_location)
          context.fun = new_fun
        else
          clear_current_debug_location
        end
      end
    end
  {% end %}

  private class WavelliteFileLocalVarScanner < Crystal::Visitor
    getter names : Set(String) = Set(String).new
    @known_vars : Crystal::MetaVars

    def initialize(@known_vars : Crystal::MetaVars)
    end

    def visit(node : Def | FunDef | Macro | ProcLiteral | LibDef | TypeDef | CStructOrUnionDef | EnumDef | Alias | AnnotationDef)
      false
    end

    def visit(node : Var)
      if @known_vars.has_key?(node.name)
        @names << node.name
      end
      true
    end

    def visit(node : UninitializedVar)
      if (v = node.var).is_a?(Var) && @known_vars.has_key?(v.name)
        @names << v.name
      end
      true
    end

    def visit(node : ASTNode)
      true
    end
  end

  @wavellite_file_init_seq : Int32 = 0
  @wavellite_in_file_init : Bool = false

  private def wavellite_flatten_top_statements(node : ASTNode, out_list : Array(ASTNode)) : Nil
    case node
    when Expressions
      node.expressions.each { |child| wavellite_flatten_top_statements(child, out_list) }
    when ModuleDef
      wavellite_flatten_top_statements(node.body, out_list)
    when ClassDef
      node.hook_expansions.try &.each { |hook| wavellite_flatten_top_statements(hook, out_list) }
      wavellite_flatten_top_statements(node.body, out_list)
    else
      out_list << node
    end
  end

  def visit(node : FileNode)
    can_split = @program.codegen_target.wasm? &&
                @llvm_mod == @main_mod &&
                (context.fun == @main || @wavellite_in_file_init) &&
                @ensure_exception_handlers.nil? &&
                @rescue_block.nil? &&
                @catch_pad.nil? &&
                context.closure_vars.nil? &&
                context.return_phi.nil? &&
                context.break_phi.nil? &&
                context.next_phi.nil? &&
                context.while_block.nil?

    unless can_split
      return previous_def(node)
    end

    seq = (@wavellite_file_init_seq += 1)
    fn_name = "__wavellite_file_init_#{seq}"
    arg_types = [@main_llvm_context.int32, @main_llvm_context.pointer]
    ret_void = @main_llvm_context.void
    fn_llvm_type = LLVM::Type.function(arg_types, ret_void)
    file_module = @program.file_module(node.filename)
    vars = file_module.vars?
    outer_type = context.type
    prev_argc = @argc
    prev_argv = @argv
    prev_in_init = @wavellite_in_file_init

    stmts = [] of ASTNode
    wavellite_flatten_top_statements(node.node, stmts)
    has_closures = vars ? !closured_vars(vars, file_module).nil? : false

    file_typed_fn = in_main do
      define_main_function(fn_name, fn_llvm_type, needs_alloca: true) do |func|
        func.linkage = LLVM::Linkage::Internal
        func.add_attribute_at(LLVM::AttributeIndex::FunctionIndex, enum_attribute(:no_inline))
        func.personality_function = wasm_personality_fun.func
        set_internal_fun_debug_location(func, fn_name, node.location)

        file_ctx = Context.new(func, fn_llvm_type, outer_type)
        file_ctx.return_type = @program.nil_type

        with_context(file_ctx) do
          @argc = func.params[0]
          @argc.name = "argc"
          @argv = func.params[1]
          @argv.name = "argv"
          @wavellite_in_file_init = true
          @needs_value = false

          if !has_closures && stmts.size > 20
            stmt_vars = Array(Set(String)?).new(stmts.size, nil)
            last_stmt = Hash(String, Int32).new
            if vars && !vars.empty?
              stmts.each_with_index do |st, idx|
                scanner = WavelliteFileLocalVarScanner.new(vars)
                st.accept(scanner)
                unless scanner.names.empty?
                  stmt_vars[idx] = scanner.names
                  scanner.names.each { |vname| last_stmt[vname] = idx }
                end
              end
            end

            chunk_idx = 0
            start_idx = 0
            max_reach = 0
            chunk_var_names = Set(String).new

            stmts.each_with_index do |_st, idx|
              if sv = stmt_vars[idx]
                sv.each do |vname|
                  chunk_var_names << vname
                  reach = last_stmt[vname]
                  max_reach = reach if reach > max_reach
                end
              end

              if idx >= max_reach && (idx - start_idx + 1 >= 16 || chunk_var_names.size >= 24 || idx == stmts.size - 1)
                c_start = start_idx
                c_end = idx
                c_vars = chunk_var_names
                chunk_idx += 1
                chunk_name = "__wavellite_file_chunk_#{seq}_#{chunk_idx}"
                chunk_parent_argc = @argc
                chunk_parent_argv = @argv

                chunk_fn = in_main do
                  define_main_function(chunk_name, fn_llvm_type, needs_alloca: true) do |cfunc|
                    cfunc.linkage = LLVM::Linkage::Internal
                    cfunc.add_attribute_at(LLVM::AttributeIndex::FunctionIndex, enum_attribute(:no_inline))
                    cfunc.personality_function = wasm_personality_fun.func
                    set_internal_fun_debug_location(cfunc, chunk_name, stmts[c_start].location || node.location)

                    c_ctx = Context.new(cfunc, fn_llvm_type, outer_type)
                    c_ctx.return_type = @program.nil_type
                    with_context(c_ctx) do
                      @argc = cfunc.params[0]
                      @argc.name = "argc"
                      @argv = cfunc.params[1]
                      @argv.name = "argv"
                      @wavellite_in_file_init = true
                      @needs_value = false

                      if vars && !c_vars.empty?
                        sub_vars = MetaVars.new
                        c_vars.each do |vname|
                          if mv = vars[vname]?
                            sub_vars[vname] = mv
                          end
                        end
                        set_current_debug_location Location.new(node.filename, 1, 1) if @debug.line_numbers?
                        alloca_non_closured_vars(sub_vars, file_module)
                        emit_vars_debug_info(sub_vars) if @debug.variables?
                      end

                      c_start.upto(c_end) do |k|
                        break if @builder.end
                        accept stmts[k]
                      end

                      unless @builder.end
                        clear_current_debug_location if @debug.line_numbers?
                        ret
                      end
                    end
                  end
                end

                @argc = chunk_parent_argc
                @argv = chunk_parent_argv
                @wavellite_in_file_init = true
                call chunk_fn, [@argc, @argv] unless @builder.end

                start_idx = idx + 1
                max_reach = start_idx
                chunk_var_names = Set(String).new
              end
            end
          else
            if vars
              set_current_debug_location Location.new(node.filename, 1, 1) if @debug.line_numbers?
              alloca_vars vars, file_module
              emit_vars_debug_info(vars) if @debug.variables?
            end
            accept node.node
          end

          unless @builder.end
            clear_current_debug_location if @debug.line_numbers?
            ret
          end
        end
      end
    end

    @argc = prev_argc
    @argv = prev_argv
    @wavellite_in_file_init = prev_in_init

    call file_typed_fn, [@argc, @argv] unless @builder.end
    @last = llvm_nil
    false
  end
end

class Crystal::Compiler::CompilationUnit
  def compile(isolate_context = false)
    WavelliteEmbeddedCompiler.check_cancel!
    previous_def(isolate_context)
    WavelliteEmbeddedCompiler.record_unit_compiled!(@reused_previous_compilation)
  end
end

class Crystal::MacroInterpreter
  def interpret_system(node)
    cmd = node.args.map do |arg|
      arg.accept self
      @last.to_macro_id
    end.join(" ")

    trimmed_cmd = cmd.strip
    if trimmed_cmd == "uname -m"
      @last = MacroId.new("wasm32\n")
      return @last
    elsif trimmed_cmd == "uname -s" || trimmed_cmd == "uname"
      @last = MacroId.new("Emscripten\n")
      return @last
    elsif trimmed_cmd == "date" || trimmed_cmd.starts_with?("date ")
      now = Time.utc
      if plus_idx = trimmed_cmd.index('+')
        fmt = trimmed_cmd[(plus_idx + 1)..].strip
        if (fmt.starts_with?('"') && fmt.ends_with?('"')) || (fmt.starts_with?('\'') && fmt.ends_with?('\''))
          fmt = fmt[1..-2]
        end
        fmt = fmt.gsub("%Z", "UTC")
        formatted = begin
          now.to_s(fmt)
        rescue
          now.to_s("%Y-%m-%d %H:%M:%S UTC")
        end
        @last = MacroId.new("#{formatted}\n")
      else
        @last = MacroId.new("#{now.to_s("%a %b %e %H:%M:%S UTC %Y")}\n")
      end
      return @last
    end

    if cmd.includes?("pkg-config")
      if cmd.includes?("bdw-gc") && cmd.includes?("--modversion")
        @last = MacroId.new("8.2.8\n")
        return @last
      elsif cmd.includes?("hash pkg-config")
        @last = MacroId.new("false")
        return @last
      end
    end

    node.raise "error executing macro command `#{cmd}`: external shell commands are disabled inside Wavellite's browser WebAssembly sandbox"
  end
end

class Fiber
  def self.unsafe_each(&)
    ptr = pointerof(@@fibers).as(Pointer(Void*)).value
    return if ptr.null?
    previous_def { |f| yield f }
  end
end

{% if flag?(:emscripten) %}
  # The single-threaded compiler host never switches cooperative fibers; override
  # the two wasm fiber hooks so `asyncify.*` imports are eliminated by `--gc-sections`
  # without running an expensive whole-program Asyncify pass over LLVM 24 archives.
  fun __crystal_wasm_fiber_swap(old_ctx : Fiber::Context*, new_ctx : Fiber::Context*) : Void
  end

  fun __crystal_wasm_fiber_trampoline(proc_ptr : Void*) : Int32
    proc_ptr.as(Proc(Int32)*).value.call
  end
{% end %}

class Thread
  def self.unsafe_each(&)
    ptr = pointerof(@@threads).as(Pointer(Void*)).value
    return if ptr.null?
    previous_def { |t| yield t }
  end
end

{% if !flag?(:gc_none) && !flag?(:interpreted) %}
  module GC
    @@wavellite_compiler_gc_initialized : Bool = false

    def self.init : Nil
      return if @@wavellite_compiler_gc_initialized
      @@wavellite_compiler_gc_initialized = true
      previous_def
    end
  end
{% end %}

lib LibCrystalCompilerMain
  @[Raises]
  fun __crystal_main(argc : Int32, argv : UInt8**) : Void
end

lib LibWavelliteExt
  fun wavellite_lld_link(argc : LibC::Int, argv : LibC::Char**, diag_buf : LibC::Char*, diag_cap : LibC::Int) : LibC::Int
  fun wavellite_stdlib_vfs_data(out_len : LibC::SizeT*) : UInt8*
  fun wavellite_stdlib_vfs_sha256 : LibC::Char*

  fun wavellite_ipc_push_progress(stage_idx : LibC::Int, total_stages : LibC::Int, stage_name : LibC::Char*, elapsed_ms : Float64, heap_mb : Float64) : Void
  fun wavellite_ipc_push_diag(diag_json : LibC::Char*) : Void
  fun wavellite_ipc_is_cancelled : LibC::Int
end

module WavelliteEmbeddedCompiler
  VERSION_BANNER = "Crystal #{Crystal::Config.version} • LLVM #{LLVM.version} • In-Browser WebAssembly"
  EXIT_CANCELLED = 130

  DSO_PRELUDE_CODE = <<-'CRYSTAL'
    {% if !flag?(:gc_none) %}
      # Prevent single-stack `bdwgc` (`-Denable_threads=OFF`) `GC_clear_stack` from
      # zeroing linear memory between heap-allocated cooperative fiber stacks and the main stack.
      fun gc_clear_stack = GC_clear_stack(arg : Void*) : Void*
        arg
      end

      module GC
        @@__wavellite_dso_start : Void* = Pointer(Void).null
        @@__wavellite_dso_end : Void* = Pointer(Void).null

        # :nodoc:
        def self.__wavellite_set_dso_range(s : Void*, e : Void*) : Nil
          @@__wavellite_dso_start = s
          @@__wavellite_dso_end = e
        end

        def self.init : Nil
          previous_def
          if !@@__wavellite_dso_start.null? && @@__wavellite_dso_end > @@__wavellite_dso_start
            LibGC.add_roots(@@__wavellite_dso_start, @@__wavellite_dso_end)
          end
        end
      end
    {% end %}

    class ::Process::Status
      def exit_reason : ExitReason
        ExitReason::Normal
      end
    end

    lib LibWavelliteHost
      fun wavellite_pty_set_mode(raw : Int32, echo : Int32) : Int32
      fun wavellite_pty_get_mode(out_raw : Int32*, out_echo : Int32*) : Int32
      fun wavellite_pty_read(buf : UInt8*, max_len : Int32, nonblocking : Int32) : Int32
      fun wavellite_pty_has_ready : Int32
      fun wavellite_wait_ms(ms : Int32) : Int32
      fun wavellite_net_notify_port(port : Int32, proto : Int32, is_open : Int32) : Void
      fun wavellite_net_poll_packet(out_type : Int32*, out_id : Int32*, buf : UInt8*, buf_cap : Int32) : Int32
      fun wavellite_net_ui_send(conn_id : Int32, proto : Int32, port : Int32, buf : UInt8*, len : Int32) : Void
      fun wavellite_net_ui_close(conn_id : Int32) : Void
      fun wavellite_http_fetch(
        method : UInt8*, method_len : Int32,
        url : UInt8*, url_len : Int32,
        headers_json : UInt8*, headers_len : Int32,
        body : UInt8*, body_len : Int32,
        out_status : Int32*,
        out_headers_ptr : UInt8**, out_headers_len : Int32*,
        out_body_ptr : UInt8**, out_body_len : Int32*
      ) : Int32
      fun wavellite_ws_connect(url : UInt8*, url_len : Int32, protocols : UInt8*, protocols_len : Int32) : Int32
      fun wavellite_ws_send(ws_id : Int32, opcode : Int32, buf : UInt8*, len : Int32) : Int32
      fun wavellite_ws_close(ws_id : Int32) : Void
    end

    module Wavellite
      module RuntimeHooks
        @@net_poller : (-> Bool)? = nil
        @@in_frame_tick : Bool = false

        def self.register_net_poller(&block : -> Bool) : Nil
          @@net_poller = block
        end

        @[AlwaysInline]
        def self.poll_network! : Bool
          if poller = @@net_poller
            poller.call
          else
            false
          end
        end

        def self.on_frame_tick! : Nil
          return if @@in_frame_tick
          @@in_frame_tick = true
          begin
            if ev = Crystal::Scheduler.event_loop?
              ev.run(blocking: false)
            else
              poll_network!
            end
            if Crystal::Scheduler.wavellite_has_ready_fibers?
              Fiber.yield
            end
          ensure
            @@in_frame_tick = false
          end
        end
      end
    end

    class Crystal::Scheduler
      # :nodoc:
      getter thread : Thread

      # :nodoc:
      def detach_syscall? : Bool
        false
      end

      # :nodoc:
      def self.wavellite_has_ready_fibers? : Bool
        if sched = Thread.current?.try(&.scheduler?)
          !sched.@runnables.empty?
        else
          false
        end
      end
    end

    fun sched_yield : Int32
      Fiber.yield
      0
    end

    fun __wavellite_on_frame_tick : Void
      Wavellite::RuntimeHooks.on_frame_tick!
    end

    {% if flag?(:without_mt) && !Fiber.has_constant?("ExecutionContext") %}
      # Cooperative single-threaded `Fiber::ExecutionContext` shim for WebAssembly (`-Dwithout_mt`)
      # so Crystal 1.15+ apps and shards (such as `D-Shwagginz/doo-cr` v0.1 & v0.2+) that use
      # `ExecutionContext::Isolated`, `Monitor`, `Concurrent`, `Parallel`, or `.default` run seamlessly.
      module Fiber::ExecutionContext
        class ThreadPool
          def detach(thread : Thread) : Nil
          end

          def checkout(scheduler : Crystal::Scheduler) : Nil
          end
        end

        class Monitor
          @busy : Bool = false

          private def transfer_schedulers_blocked_on_syscall : Nil
          end
        end

        def self.thread_pool : ThreadPool
          @@thread_pool ||= ThreadPool.new
        end

        def self.default_workers_count : Int32
          1
        end

        def self.default : Parallel
          @@default ||= Parallel.new("default", 1)
        end

        def self.current : ExecutionContext
          default
        end

        def self.current? : ExecutionContext?
          default
        end

        def self.each(& : ExecutionContext ->) : Nil
          yield default
        end

        def each_scheduler(& : Crystal::Scheduler ->) : Nil
          if sched = Thread.current?.try(&.scheduler?)
            yield sched
          end
        end

        def spawn(*, name : String? = nil, same_thread : Bool = false, &block : ->) : Fiber
          ::spawn(name: name, &block)
        end

        class Parallel
          include Fiber::ExecutionContext

          getter name : String
          getter capacity : Int32

          def initialize(@name : String = "parallel", @capacity : Int32 = 1)
          end

          def size : Int32
            1
          end

          def resize(maximum : Int32) : Nil
            @capacity = maximum.clamp(1..)
          end
        end

        class Concurrent
          include Fiber::ExecutionContext

          getter name : String

          def initialize(@name : String = "concurrent", *_args, **_kwargs)
          end

          def resize(maximum : Int32) : Nil
          end
        end

        class Isolated
          include Fiber::ExecutionContext

          getter name : String
          @fiber : Fiber? = nil
          @done : Bool = false
          @exception : Exception? = nil
          @waiters = Deque(Fiber).new

          def initialize(@name : String = "isolated", @spawn_context : Fiber::ExecutionContext = Fiber::ExecutionContext.default, &func : ->)
            @fiber = ::spawn(name: @name) do
              begin
                func.call
              rescue ex
                @exception = ex
              ensure
                @done = true
                while w = @waiters.shift?
                  w.enqueue
                end
              end
            end
            Fiber.yield
          end

          def wait : Nil
            until @done
              @waiters << Fiber.current
              Fiber.suspend
            end
            if ex = @exception
              raise ex
            end
          end

          def join : Nil
            wait
          end

          def status : String
            @done ? "shutdown" : "running"
          end
        end
      end
    {% end %}

    module Crystal::System::FileDescriptor
      private def system_lock(blocking : Bool, exclusive : Bool) : Nil
      end

      private def system_unlock : Nil
      end

      private def system_raw(enable : Bool)
        LibWavelliteHost.wavellite_pty_get_mode(out _prev_raw, out _prev_echo)
        if enable
          LibWavelliteHost.wavellite_pty_set_mode(1, 0)
        else
          LibWavelliteHost.wavellite_pty_set_mode(0, 1)
        end
      end

      private def system_raw(enable : Bool, & : ->)
        LibWavelliteHost.wavellite_pty_get_mode(out prev_raw, out prev_echo)
        if enable
          LibWavelliteHost.wavellite_pty_set_mode(1, 0)
        else
          LibWavelliteHost.wavellite_pty_set_mode(0, prev_echo)
        end
        begin
          yield
        ensure
          LibWavelliteHost.wavellite_pty_set_mode(prev_raw, prev_echo)
        end
      end

      private def system_echo(enable : Bool)
        LibWavelliteHost.wavellite_pty_get_mode(out cur_raw, out _cur_echo)
        LibWavelliteHost.wavellite_pty_set_mode(cur_raw, enable ? 1 : 0)
      end

      private def system_echo(enable : Bool, & : ->)
        LibWavelliteHost.wavellite_pty_get_mode(out prev_raw, out prev_echo)
        LibWavelliteHost.wavellite_pty_set_mode(prev_raw, enable ? 1 : 0)
        begin
          yield
        ensure
          LibWavelliteHost.wavellite_pty_set_mode(prev_raw, prev_echo)
        end
      end
    end

    module Crystal::System::Thread
      def self.sleep(time : ::Time::Span) : Nil
        rem_ms = time.total_milliseconds.ceil.to_i64
        return if rem_ms <= 0
        while rem_ms > 0
          chunk = rem_ms > 50 ? 50_i32 : rem_ms.to_i32
          LibWavelliteHost.wavellite_wait_ms(chunk)
          rem_ms -= chunk
        end
      end
    end

    class Crystal::EventLoop::Emscripten < Crystal::EventLoop
      private def system_run(blocking : Bool, & : Fiber ->) : Nil
        woke_net = Wavellite::RuntimeHooks.poll_network!

        if blocking && !woke_net
          if next_wake = @timers_lock.sync { @timers.next_ready? }
            now = Crystal::System::Time.instant
            if next_wake > now
              ms = (next_wake - now).total_milliseconds.ceil.to_i32.clamp(1, 20)
              LibWavelliteHost.wavellite_wait_ms(ms)
              Wavellite::RuntimeHooks.poll_network!
            end
          else
            LibWavelliteHost.wavellite_wait_ms(15)
            Wavellite::RuntimeHooks.poll_network!
          end
        end

        loop do
          fiber = @timers_lock.sync do
            ready : Fiber? = nil
            @timers.dequeue_ready do |ev|
              f = ev.value.fiber
              case ev.value.type
              in .timeout?
                if f.try_cancel?(ev.value.cancelation_token)
                  ev.value.timed_out!
                  ev.value.wake_at = nil
                  ready = f
                  break
                end
                ev.value.wake_at = nil
              in .sleep?, .resume?
                ev.value.timed_out!
                ev.value.wake_at = nil
                ready = f
                break
              end
            end
            ready
          end
          break unless fiber

          yield fiber
        end
      end

      def read(file_descriptor : Crystal::System::FileDescriptor, slice : Bytes) : Int32
        if file_descriptor.fd == 0
          return 0 if slice.empty?
          loop do
            Wavellite::RuntimeHooks.poll_network!
            nonblock = other_live_fibers? ? 1 : 0
            n = LibWavelliteHost.wavellite_pty_read(slice.to_unsafe, slice.size, nonblock)
            return n if n >= 0
            if n == -2
              sleep(10.milliseconds)
              next
            end
            raise IO::Error.new("Error reading virtual PTY stdin")
          end
        end
        previous_def(file_descriptor, slice)
      end
    end

    fun __wavellite_user_entry(dso_start : Void*, dso_end : Void*, argc : Int32, argv : UInt8**) : Int32
      {% if !flag?(:gc_none) %}
        GC.__wavellite_set_dso_range(dso_start, dso_end)
      {% end %}
      Crystal.main(argc, argv)
    end
  CRYSTAL

  NET_POSTLUDE_CODE = <<-'CRYSTAL'
    {% if @top_level.has_constant?("Socket") %}
      module Wavellite
        module ExtWebSocketRegistry
          class WsState
            property opened : Bool = false
            property closed : Bool = false
            property error_msg : String? = nil
            property protocol : String? = nil
            getter frames = Deque(Tuple(Int32, Bytes)).new
            getter waiters = Deque(Fiber).new

            def wake_all! : Bool
              woke = false
              while f = @waiters.shift?
                f.enqueue
                woke = true
              end
              woke
            end
          end

          @@states = Hash(Int32, WsState).new

          def self.register(ws_id : Int32) : WsState
            st = WsState.new
            @@states[ws_id] = st
            st
          end

          def self.get(ws_id : Int32) : WsState?
            @@states[ws_id]?
          end

          def self.remove(ws_id : Int32) : Nil
            @@states.delete(ws_id)
          end

          def self.on_packet(pkt_type : Int32, ws_id : Int32, payload : Bytes) : Bool
            st = @@states[ws_id]?
            return false unless st
            case pkt_type
            when 10 # EXT_WS_OPENED
              st.protocol = payload.empty? ? nil : String.new(payload)
              st.opened = true
            when 11 # EXT_WS_MSG_TEXT
              st.frames << {1, payload.dup}
            when 12 # EXT_WS_MSG_BIN
              st.frames << {2, payload.dup}
            when 13 # EXT_WS_CLOSED
              st.frames << {8, payload.dup}
              st.closed = true
            when 14 # EXT_WS_ERROR
              st.error_msg = payload.empty? ? "WebSocket connection failed" : String.new(payload)
              st.closed = true
            end
            st.wake_all!
          end
        end

        module VirtualNet
          class BytePipe
            getter buf = IO::Memory.new
            property read_pos : Int32 = 0
            property closed : Bool = false
            property ui_conn_id : Int32 = 0
            property ui_port : Int32 = 0
            getter waiters = Deque(Fiber).new

            def initialize(@ui_conn_id : Int32 = 0, @ui_port : Int32 = 0)
            end

            def available : Int32
              @buf.pos.to_i32 - @read_pos
            end

            def wake_readers! : Bool
              woke = false
              while f = @waiters.shift?
                f.enqueue
                woke = true
              end
              woke
            end

            def push_bytes(slice : Bytes) : Bool
              if @ui_conn_id > 0
                LibWavelliteHost.wavellite_net_ui_send(@ui_conn_id, 1, @ui_port, slice.to_unsafe, slice.size)
                return false
              end
              return false if @closed || slice.empty?
              @buf.write(slice)
              wake_readers!
            end

            def push_inbound_from_ui(slice : Bytes) : Bool
              return false if @closed || slice.empty?
              @buf.write(slice)
              wake_readers!
            end

            def read_some(dest : Bytes) : Int32
              avail = available
              return 0 if avail <= 0
              n = Math.min(dest.size, avail)
              (@buf.buffer + @read_pos).copy_to(dest.to_unsafe, n)
              @read_pos += n
              if @read_pos >= @buf.pos.to_i32
                @buf.clear
                @read_pos = 0
              elsif @read_pos > 65536
                rem = @buf.pos.to_i32 - @read_pos
                tmp = Bytes.new(rem)
                (@buf.buffer + @read_pos).copy_to(tmp.to_unsafe, rem)
                @buf.clear
                @buf.write(tmp)
                @read_pos = 0
              end
              n
            end

            def close_write! : Bool
              return false if @closed
              @closed = true
              if @ui_conn_id > 0
                LibWavelliteHost.wavellite_net_ui_close(@ui_conn_id)
              end
              wake_readers!
            end
          end

          record UdpPacket, data : Bytes, sender : ::Socket::IPAddress, ui_conn_id : Int32 = 0

          class VSocket
            getter fd : Int32
            property family : ::Socket::Family
            property type : ::Socket::Type
            property protocol : ::Socket::Protocol
            property local_addr : ::Socket::IPAddress? = nil
            property remote_addr : ::Socket::IPAddress? = nil
            property listening : Bool = false
            property closed : Bool = false
            property blocking : Bool = true
            property close_on_exec : Bool = true

            property reuse_address : Bool = true
            property reuse_port : Bool = false
            property broadcast : Bool = false
            property keepalive : Bool = false
            property tcp_nodelay : Bool = true
            property send_buffer_size : Int32 = 65536
            property recv_buffer_size : Int32 = 65536
            property linger : Int32? = nil
            property tcp_keepalive_idle : Int32 = 60
            property tcp_keepalive_interval : Int32 = 10
            property tcp_keepalive_count : Int32 = 5

            property rx : BytePipe? = nil
            property tx : BytePipe? = nil
            getter accept_queue = Deque(Int32).new
            getter accept_waiters = Deque(Fiber).new
            getter udp_queue = Deque(UdpPacket).new
            getter udp_waiters = Deque(Fiber).new

            def initialize(@fd : Int32, @family : ::Socket::Family, @type : ::Socket::Type, @protocol : ::Socket::Protocol, @blocking : Bool = true)
            end

            def wake_accept_waiters! : Bool
              woke = false
              while f = @accept_waiters.shift?
                f.enqueue
                woke = true
              end
              woke
            end

            def wake_udp_waiters! : Bool
              woke = false
              while f = @udp_waiters.shift?
                f.enqueue
                woke = true
              end
              woke
            end
          end

          VIRTUAL_FD_BASE = 10_000
          @@next_fd : Int32 = VIRTUAL_FD_BASE
          @@next_ephemeral_port : Int32 = 49152
          @@next_dns_id : Int32 = 1

          @@sockets = Hash(Int32, VSocket).new
          class_getter tcp_servers = Hash(Int32, VSocket).new
          class_getter udp_endpoints = Hash(Int32, VSocket).new
          @@ui_tcp_conns = Hash(Int32, BytePipe).new
          @@ui_udp_reply = Hash(Int32, Tuple(Int32, Int32)).new
          @@dns_forward = Hash(String, String).new
          @@dns_reverse = Hash(String, String).new
          @@poll_buf = Bytes.new(65536)
          @@hook_registered : Bool = false

          def self.ensure_hook! : Nil
            return if @@hook_registered
            @@hook_registered = true
            Wavellite::RuntimeHooks.register_net_poller do
              Wavellite::VirtualNet.poll_host_packets!
            end
          end

          def self.virtual_fd?(fd : Int32) : Bool
            fd >= VIRTUAL_FD_BASE
          end

          def self.loopback_host?(host : String) : Bool
            h = host.downcase.strip
            h = h[1..-2] if h.starts_with?('[') && h.ends_with?(']')
            h == "localhost" || h == "127.0.0.1" || h == "::1" || h == "0.0.0.0" || h == "::" || h.starts_with?("127.")
          end

          def self.register_external_host(domain : String) : String
            key = domain.downcase
            if existing = @@dns_forward[key]?
              return existing
            end
            idx = @@next_dns_id
            @@next_dns_id += 1
            hi = (idx >> 8) & 0xff
            lo = idx & 0xff
            lo = 1 if lo == 0
            ip = "198.18.#{hi}.#{lo}"
            @@dns_forward[key] = ip
            @@dns_reverse[ip] = domain
            ip
          end

          def self.display_host(ip : String) : String
            @@dns_reverse[ip]? || ip
          end

          def self.alloc_ephemeral_port : Int32
            2048.times do
              p = @@next_ephemeral_port
              @@next_ephemeral_port += 1
              @@next_ephemeral_port = 49152 if @@next_ephemeral_port > 65500
              unless @@tcp_servers.has_key?(p) || @@udp_endpoints.has_key?(p)
                return p
              end
            end
            @@next_ephemeral_port
          end

          def self.create_socket(family : ::Socket::Family, type : ::Socket::Type, protocol : ::Socket::Protocol, blocking : Bool = true) : VSocket
            ensure_hook!
            fd = @@next_fd
            @@next_fd += 1
            vs = VSocket.new(fd, family, type, protocol, blocking)
            @@sockets[fd] = vs
            vs
          end

          def self.get(fd : Int32) : VSocket?
            @@sockets[fd]?
          end

          def self.get!(fd : Int32) : VSocket
            @@sockets[fd]? || raise ::Socket::Error.from_os_error("Bad virtual socket descriptor #{fd}", Errno::EBADF)
          end

          def self.close_socket(fd : Int32) : Nil
            vs = @@sockets.delete(fd)
            return unless vs
            vs.closed = true
            if tx = vs.tx
              tx.close_write!
            end
            if rx = vs.rx
              rx.close_write!
            end
            if la = vs.local_addr
              if vs.listening && @@tcp_servers[la.port]? == vs
                @@tcp_servers.delete(la.port)
                LibWavelliteHost.wavellite_net_notify_port(la.port, 1, 0)
              end
              if vs.type.dgram? && @@udp_endpoints[la.port]? == vs
                @@udp_endpoints.delete(la.port)
                LibWavelliteHost.wavellite_net_notify_port(la.port, 2, 0)
              end
            end
            vs.wake_accept_waiters!
            vs.wake_udp_waiters!
          end

          def self.poll_host_packets! : Bool
            woke_any = false
            while true
              pkt_type = 0
              pkt_id = 0
              n = LibWavelliteHost.wavellite_net_poll_packet(pointerof(pkt_type), pointerof(pkt_id), @@poll_buf.to_unsafe, @@poll_buf.size)
              break if n < 0
              slice = @@poll_buf[0, n]

              case pkt_type
              when 1 # UI_TCP_OPEN
                next if n < 2
                port = slice[0].to_i32 | (slice[1].to_i32 << 8)
                initial = n > 2 ? slice[2, n - 2] : Bytes.empty
                if srv = @@tcp_servers[port]?
                  c2s = BytePipe.new
                  c2s.push_inbound_from_ui(initial) unless initial.empty?
                  s2c = BytePipe.new(ui_conn_id: pkt_id, ui_port: port)
                  peer = create_socket(srv.family, ::Socket::Type::STREAM, ::Socket::Protocol::TCP, true)
                  peer.rx = c2s
                  peer.tx = s2c
                  peer.local_addr = ::Socket::IPAddress.new("127.0.0.1", port)
                  peer.remote_addr = ::Socket::IPAddress.new("127.0.0.1", alloc_ephemeral_port)
                  @@ui_tcp_conns[pkt_id] = c2s
                  srv.accept_queue << peer.fd
                  woke_any = true if srv.wake_accept_waiters!
                else
                  LibWavelliteHost.wavellite_net_ui_close(pkt_id)
                end
              when 2 # UI_TCP_DATA
                if pipe = @@ui_tcp_conns[pkt_id]?
                  woke_any = true if pipe.push_inbound_from_ui(slice)
                end
              when 3 # UI_TCP_EOF
                if pipe = @@ui_tcp_conns.delete(pkt_id)
                  woke_any = true if pipe.close_write!
                end
              when 4 # UI_UDP_DATA
                next if n < 4
                dst_port = slice[0].to_i32 | (slice[1].to_i32 << 8)
                src_port = slice[2].to_i32 | (slice[3].to_i32 << 8)
                src_port = alloc_ephemeral_port if src_port <= 0
                dgram = n > 4 ? slice[4, n - 4].dup : Bytes.empty
                if ep = @@udp_endpoints[dst_port]?
                  @@ui_udp_reply[src_port] = {pkt_id, dst_port}
                  ep.udp_queue << UdpPacket.new(dgram, ::Socket::IPAddress.new("127.0.0.1", src_port), pkt_id)
                  woke_any = true if ep.wake_udp_waiters!
                else
                  LibWavelliteHost.wavellite_net_ui_close(pkt_id)
                end
              when 10..14
                woke_any = true if Wavellite::ExtWebSocketRegistry.on_packet(pkt_type, pkt_id, slice)
              end
            end
            woke_any
          end

          def self.deliver_udp(data : Bytes, from_addr : ::Socket::IPAddress, to_addr : ::Socket::IPAddress) : Int32
            if ui_info = @@ui_udp_reply[to_addr.port]?
              conn_id, orig_dst = ui_info
              LibWavelliteHost.wavellite_net_ui_send(conn_id, 2, orig_dst, data.to_unsafe, data.size)
              return data.size
            end
            if ep = @@udp_endpoints[to_addr.port]?
              ep.udp_queue << UdpPacket.new(data.dup, from_addr)
              ep.wake_udp_waiters!
              return data.size
            end
            data.size
          end
        end
      end

      struct ::Socket::Addrinfo
        @wavellite_ip : ::Socket::IPAddress? = nil

        protected def initialize(@family : Family, @type : Type, @protocol : Protocol, ip : ::Socket::IPAddress)
          @size = ip.size
          @addr = uninitialized LibC::SockaddrIn6
          @wavellite_ip = ip
          @ip_address = ip
        end

        def system_ip_address : ::Socket::IPAddress
          @wavellite_ip || ::Socket::IPAddress.new("127.0.0.1", 0)
        end

        private def self.getaddrinfo(domain, service, family, type, protocol, timeout, &)
          Wavellite::VirtualNet.ensure_hook!
          port = case service
                 when Int
                   service.to_i32
                 else
                   s = service.to_s.downcase
                   case s
                   when "http", "ws"   then 80
                   when "https", "wss" then 443
                   else                     s.to_i32? || 0
                   end
                 end

          raw_dom = domain.to_s.strip
          clean_dom = (raw_dom.starts_with?('[') && raw_dom.ends_with?(']')) ? raw_dom[1..-2] : raw_dom

          ip = if clean_dom.empty? || clean_dom == "0.0.0.0" || (clean_dom == "::" && family != Family::INET6)
                 ::Socket::IPAddress.new("0.0.0.0", port)
               elsif clean_dom.downcase == "localhost" || clean_dom == "127.0.0.1"
                 ::Socket::IPAddress.new("127.0.0.1", port)
               elsif clean_dom == "::1"
                 ::Socket::IPAddress.new(family == Family::INET6 ? "::1" : "127.0.0.1", port)
               elsif clean_dom == "::"
                 ::Socket::IPAddress.new("::", port)
               elsif parsed = (::Socket::IPAddress.new(clean_dom, port) rescue nil)
                 parsed
               else
                 synth = Wavellite::VirtualNet.register_external_host(clean_dom)
                 ::Socket::IPAddress.new(synth, port)
               end

          resolved_family = ip.family
          resolved_type = type || Type::STREAM
          resolved_proto = protocol == Protocol::IP ? (resolved_type.dgram? ? Protocol::UDP : Protocol::TCP) : protocol
          yield new(resolved_family, resolved_type, resolved_proto, ip)
        end
      end

      module Crystal::System::Socket
        private def extract_ip_address(addr) : ::Socket::IPAddress
          case addr
          when ::Socket::Addrinfo
            addr.ip_address
          when ::Socket::IPAddress
            addr
          else
            raise ::Socket::Error.new("Unsupported address type #{addr.class} in browser WebAssembly sandbox")
          end
        end

        private def system_bind(addr, addrstr)
          vs = Wavellite::VirtualNet.get!(fd)
          ip = extract_ip_address(addr)
          port = ip.port == 0 ? Wavellite::VirtualNet.alloc_ephemeral_port : ip.port

          if vs.type.dgram?
            if (existing = Wavellite::VirtualNet.udp_endpoints[port]?) && existing != vs && !existing.closed && !vs.reuse_port
              return Errno::EADDRINUSE
            end
            vs.local_addr = ::Socket::IPAddress.new(ip.address, port)
            Wavellite::VirtualNet.udp_endpoints[port] = vs
            LibWavelliteHost.wavellite_net_notify_port(port, 2, 1)
          else
            if (existing = Wavellite::VirtualNet.tcp_servers[port]?) && existing != vs && !existing.closed && !vs.reuse_address
              return Errno::EADDRINUSE
            end
            vs.local_addr = ::Socket::IPAddress.new(ip.address, port)
          end
          nil
        end

        private def system_listen(backlog)
          vs = Wavellite::VirtualNet.get!(fd)
          la = vs.local_addr || ::Socket::IPAddress.new("0.0.0.0", Wavellite::VirtualNet.alloc_ephemeral_port)
          vs.local_addr = la
          vs.listening = true
          Wavellite::VirtualNet.tcp_servers[la.port] = vs
          LibWavelliteHost.wavellite_net_notify_port(la.port, 1, 1)
          nil
        end

        private def system_accept : {::Socket::Handle, Bool}?
          event_loop.accept(self)
        end

        private def system_close_read
          if Wavellite::VirtualNet.virtual_fd?(fd)
            if vs = Wavellite::VirtualNet.get(fd)
              vs.rx.try(&.close_write!)
            end
            return
          end
          if LibC.shutdown(fd, LibC::SHUT_RD) != 0
            raise ::Socket::Error.from_errno("shutdown read")
          end
        end

        private def system_close_write
          if Wavellite::VirtualNet.virtual_fd?(fd)
            if vs = Wavellite::VirtualNet.get(fd)
              vs.tx.try(&.close_write!)
            end
            return
          end
          if LibC.shutdown(fd, LibC::SHUT_WR) != 0
            raise ::Socket::Error.from_errno("shutdown write")
          end
        end

        def socket_close
          return unless cur_fd = close_volatile_fd?
          if Wavellite::VirtualNet.virtual_fd?(cur_fd)
            Wavellite::VirtualNet.close_socket(cur_fd)
            return
          end
          LibC.close(cur_fd)
        end

        def socket_close(&)
          socket_close
        end

        private def system_local_address
          vs = Wavellite::VirtualNet.get!(fd)
          vs.local_addr || ::Socket::IPAddress.new("127.0.0.1", 0)
        end

        private def system_remote_address
          vs = Wavellite::VirtualNet.get!(fd)
          vs.remote_addr || raise ::Socket::Error.from_os_error("Transport endpoint is not connected", Errno::ENOTCONN)
        end

        private def system_send_buffer_size : Int32
          Wavellite::VirtualNet.get(fd).try(&.send_buffer_size) || 65536
        end

        private def system_send_buffer_size=(val : Int)
          if vs = Wavellite::VirtualNet.get(fd)
            vs.send_buffer_size = val.to_i32
          end
        end

        private def system_recv_buffer_size : Int32
          Wavellite::VirtualNet.get(fd).try(&.recv_buffer_size) || 65536
        end

        private def system_recv_buffer_size=(val : Int)
          if vs = Wavellite::VirtualNet.get(fd)
            vs.recv_buffer_size = val.to_i32
          end
        end

        private def system_reuse_address? : Bool
          Wavellite::VirtualNet.get(fd).try(&.reuse_address) || false
        end

        private def system_reuse_address=(val : Bool)
          if vs = Wavellite::VirtualNet.get(fd)
            vs.reuse_address = val
          end
        end

        private def system_reuse_port? : Bool
          Wavellite::VirtualNet.get(fd).try(&.reuse_port) || false
        end

        private def system_reuse_port=(val : Bool)
          if vs = Wavellite::VirtualNet.get(fd)
            vs.reuse_port = val
          end
        end

        private def system_broadcast? : Bool
          Wavellite::VirtualNet.get(fd).try(&.broadcast) || false
        end

        private def system_broadcast=(val : Bool)
          if vs = Wavellite::VirtualNet.get(fd)
            vs.broadcast = val
          end
        end

        private def system_keepalive? : Bool
          Wavellite::VirtualNet.get(fd).try(&.keepalive) || false
        end

        private def system_keepalive=(val : Bool)
          if vs = Wavellite::VirtualNet.get(fd)
            vs.keepalive = val
          end
        end

        private def system_linger
          Wavellite::VirtualNet.get(fd).try(&.linger)
        end

        private def system_linger=(val : Int?)
          if vs = Wavellite::VirtualNet.get(fd)
            vs.linger = val.try(&.to_i32)
          end
        end

        private def system_getsockopt(optname, optval, level = LibC::SOL_SOCKET, &)
          val = system_getsockopt(optname, optval, level)
          yield val
        end

        private def system_getsockopt(optname, optval, level = LibC::SOL_SOCKET)
          if vs = Wavellite::VirtualNet.get(fd)
            if optname == LibC::TCP_NODELAY
              return vs.tcp_nodelay ? 1 : 0
            end
          end
          optval
        end

        private def system_setsockopt(optname, optval, level = LibC::SOL_SOCKET)
          if vs = Wavellite::VirtualNet.get(fd)
            if optname == LibC::TCP_NODELAY && optval.is_a?(Int)
              vs.tcp_nodelay = optval != 0
            end
          end
          0
        end

        def self.get_blocking(fd : Handle)
          if Wavellite::VirtualNet.virtual_fd?(fd)
            return Wavellite::VirtualNet.get(fd).try(&.blocking) != false
          end
          fcntl(fd, LibC::F_GETFL) & LibC::O_NONBLOCK == 0
        end

        def self.set_blocking(fd : Handle, value : Bool)
          if Wavellite::VirtualNet.virtual_fd?(fd)
            if vs = Wavellite::VirtualNet.get(fd)
              vs.blocking = value
            end
            return 0
          end
          flags = fcntl(fd, LibC::F_GETFL)
          flags = value ? (flags & ~LibC::O_NONBLOCK) : (flags | LibC::O_NONBLOCK)
          fcntl(fd, LibC::F_SETFL, flags)
        end

        private def system_close_on_exec?
          if Wavellite::VirtualNet.virtual_fd?(fd)
            return Wavellite::VirtualNet.get(fd).try(&.close_on_exec) != false
          end
          flags = fcntl(LibC::F_GETFD)
          (flags & LibC::FD_CLOEXEC) == LibC::FD_CLOEXEC
        end

        private def system_close_on_exec=(arg : Bool)
          if Wavellite::VirtualNet.virtual_fd?(fd)
            if vs = Wavellite::VirtualNet.get(fd)
              vs.close_on_exec = arg
            end
            return arg
          end
          fcntl(LibC::F_SETFD, arg ? LibC::FD_CLOEXEC : 0)
          arg
        end

        private def system_tcp_keepalive_idle
          Wavellite::VirtualNet.get(fd).try(&.tcp_keepalive_idle) || 60
        end

        private def system_tcp_keepalive_idle=(val : Int)
          if vs = Wavellite::VirtualNet.get(fd)
            vs.tcp_keepalive_idle = val.to_i32
          end
        end

        private def system_tcp_keepalive_interval
          Wavellite::VirtualNet.get(fd).try(&.tcp_keepalive_interval) || 10
        end

        private def system_tcp_keepalive_interval=(val : Int)
          if vs = Wavellite::VirtualNet.get(fd)
            vs.tcp_keepalive_interval = val.to_i32
          end
        end

        private def system_tcp_keepalive_count
          Wavellite::VirtualNet.get(fd).try(&.tcp_keepalive_count) || 5
        end

        private def system_tcp_keepalive_count=(val : Int)
          if vs = Wavellite::VirtualNet.get(fd)
            vs.tcp_keepalive_count = val.to_i32
          end
        end
      end

      class Crystal::EventLoop::Emscripten < Crystal::EventLoop
        def socket(family : ::Socket::Family, type : ::Socket::Type, protocol : ::Socket::Protocol, blocking : Bool | ::Nil) : {::Socket::Handle, Bool}
          is_blk = blocking.nil? ? true : blocking
          vs = Wavellite::VirtualNet.create_socket(family, type, protocol, is_blk)
          {vs.fd, is_blk}
        end

        def socketpair(type : ::Socket::Type, protocol : ::Socket::Protocol) : Tuple({::Socket::Handle, ::Socket::Handle}, Bool)
          a = Wavellite::VirtualNet.create_socket(::Socket::Family::INET, type, protocol, true)
          b = Wavellite::VirtualNet.create_socket(::Socket::Family::INET, type, protocol, true)
          p1 = Wavellite::VirtualNet::BytePipe.new
          p2 = Wavellite::VirtualNet::BytePipe.new
          a.rx = p1
          a.tx = p2
          b.rx = p2
          b.tx = p1
          { {a.fd, b.fd}, true }
        end

        def connect(socket : ::Socket, address : ::Socket::Addrinfo | ::Socket::Address, timeout : ::Time::Span | ::Nil) : IO::Error?
          vs = Wavellite::VirtualNet.get!(socket.fd)
          ip = case address
               when ::Socket::Addrinfo  then address.ip_address
               when ::Socket::IPAddress then address
               else                          return ::Socket::ConnectError.new("Unsupported address #{address}")
               end

          unless Wavellite::VirtualNet.loopback_host?(ip.address)
            host_label = Wavellite::VirtualNet.display_host(ip.address)
            return ::Socket::ConnectError.new(
              "Browser WebAssembly sandbox prohibits raw #{socket.type} sockets to external host '#{host_label}:#{ip.port}' " \
              "(use HTTP::Client for HTTP/HTTPS, HTTP::WebSocket for WS/WSS, or loopback 127.0.0.1/localhost)"
            )
          end

          if vs.type.dgram?
            if vs.local_addr.nil?
              la = ::Socket::IPAddress.new("127.0.0.1", Wavellite::VirtualNet.alloc_ephemeral_port)
              vs.local_addr = la
              Wavellite::VirtualNet.udp_endpoints[la.port] = vs
            end
            vs.remote_addr = ::Socket::IPAddress.new("127.0.0.1", ip.port)
            return nil
          end

          srv = Wavellite::VirtualNet.tcp_servers[ip.port]?
          if srv.nil? || !srv.listening || srv.closed
            return ::Socket::ConnectError.from_os_error("Connection refused to 127.0.0.1:#{ip.port}", Errno::ECONNREFUSED)
          end

          c2s = Wavellite::VirtualNet::BytePipe.new
          s2c = Wavellite::VirtualNet::BytePipe.new
          ephem = Wavellite::VirtualNet.alloc_ephemeral_port
          client_ip = ::Socket::IPAddress.new("127.0.0.1", ephem)
          server_ip = ::Socket::IPAddress.new("127.0.0.1", ip.port)

          vs.local_addr = client_ip
          vs.remote_addr = server_ip
          vs.rx = s2c
          vs.tx = c2s

          peer = Wavellite::VirtualNet.create_socket(srv.family, ::Socket::Type::STREAM, ::Socket::Protocol::TCP, true)
          peer.local_addr = server_ip
          peer.remote_addr = client_ip
          peer.rx = c2s
          peer.tx = s2c

          srv.accept_queue << peer.fd
          srv.wake_accept_waiters!
          nil
        end

        def accept(socket : ::Socket) : {::Socket::Handle, Bool}?
          vs = Wavellite::VirtualNet.get(socket.fd)
          return nil unless vs

          loop do
            Wavellite::VirtualNet.poll_host_packets!
            if peer_fd = vs.accept_queue.shift?
              return {peer_fd, true}
            end
            return nil if vs.closed || socket.closed?

            vs.accept_waiters << Fiber.current
            Fiber.suspend
          end
        end

        def read(socket : ::Socket, slice : Bytes) : Int32
          return 0 if slice.empty?
          vs = Wavellite::VirtualNet.get!(socket.fd)
          if vs.type.dgram?
            bytes_read, _sender = receive_from(socket, slice)
            return bytes_read
          end

          rx = vs.rx || raise ::Socket::Error.from_os_error("Socket is not connected", Errno::ENOTCONN)
          deadline = socket.read_timeout.try { |t| Crystal::System::Time.instant + t }

          loop do
            Wavellite::VirtualNet.poll_host_packets!
            n = rx.read_some(slice)
            return n if n > 0
            return 0 if rx.closed || vs.closed || socket.closed?

            if dl = deadline
              rem = dl - Crystal::System::Time.instant
              raise IO::TimeoutError.new("Socket read timed out") if rem <= ::Time::Span.zero
              rx.waiters << Fiber.current
              sleep(rem < 20.milliseconds ? rem : 20.milliseconds)
              rx.waiters.delete(Fiber.current)
            else
              rx.waiters << Fiber.current
              Fiber.suspend
            end
          end
        end

        def write(socket : ::Socket, slice : Bytes) : Int32
          return 0 if slice.empty?
          vs = Wavellite::VirtualNet.get!(socket.fd)
          if vs.type.dgram?
            rem_addr = vs.remote_addr || raise ::Socket::Error.from_os_error("UDP socket is not connected", Errno::EDESTADDRREQ)
            return send_to(socket, slice, rem_addr)
          end

          tx = vs.tx || raise ::Socket::Error.from_os_error("Socket is not connected", Errno::ENOTCONN)
          if tx.closed || vs.closed
            raise ::Socket::Error.from_os_error("Broken pipe", Errno::EPIPE)
          end
          tx.push_bytes(slice)
          Fiber.yield
          slice.size
        end

        def send_to(socket : ::Socket, slice : Bytes, address : ::Socket::Address) : Int32
          vs = Wavellite::VirtualNet.get!(socket.fd)
          dst_ip = address.as?(::Socket::IPAddress) || raise ::Socket::Error.new("Unsupported UDP destination #{address}")
          unless Wavellite::VirtualNet.loopback_host?(dst_ip.address)
            host_label = Wavellite::VirtualNet.display_host(dst_ip.address)
            raise ::Socket::ConnectError.new("Browser WebAssembly sandbox prohibits raw UDP datagrams to external host '#{host_label}:#{dst_ip.port}'")
          end
          src_ip = vs.local_addr || begin
            la = ::Socket::IPAddress.new("127.0.0.1", Wavellite::VirtualNet.alloc_ephemeral_port)
            vs.local_addr = la
            Wavellite::VirtualNet.udp_endpoints[la.port] = vs
            la
          end
          res = Wavellite::VirtualNet.deliver_udp(slice, src_ip, ::Socket::IPAddress.new("127.0.0.1", dst_ip.port))
          Fiber.yield
          res
        end

        def receive_from(socket : ::Socket, slice : Bytes) : Tuple(Int32, ::Socket::Address)
          vs = Wavellite::VirtualNet.get!(socket.fd)
          deadline = socket.read_timeout.try { |t| Crystal::System::Time.instant + t }

          loop do
            Wavellite::VirtualNet.poll_host_packets!
            if pkt = vs.udp_queue.shift?
              n = Math.min(slice.size, pkt.data.size)
              pkt.data.to_unsafe.copy_to(slice.to_unsafe, n) if n > 0
              return {n, pkt.sender.as(::Socket::Address)}
            end
            if vs.closed || socket.closed?
              raise ::Socket::Error.new("Closed UDP socket")
            end

            if dl = deadline
              rem = dl - Crystal::System::Time.instant
              raise IO::TimeoutError.new("UDP receive timed out") if rem <= ::Time::Span.zero
              vs.udp_waiters << Fiber.current
              sleep(rem < 20.milliseconds ? rem : 20.milliseconds)
              vs.udp_waiters.delete(Fiber.current)
            else
              vs.udp_waiters << Fiber.current
              Fiber.suspend
            end
          end
        end

        def shutdown(socket : ::Socket) : Nil
          if vs = Wavellite::VirtualNet.get(socket.fd)
            vs.closed = true
            vs.tx.try(&.close_write!)
            vs.rx.try(&.close_write!)
            vs.wake_accept_waiters!
            vs.wake_udp_waiters!
          end
        end

        def close(socket : ::Socket) : Nil
          socket.socket_close
        end
      end
    {% end %}

    {% if @top_level.has_constant?("HTTP") %}
      require "http/request"
      require "http/client/response"
    {% end %}

    {% if @top_level.has_constant?("HTTP") && HTTP.has_constant?("Client") %}
      class ::HTTP::Client
        @wavellite_tls : Bool = false

        def initialize(@host : String, port = nil, tls : TLSContext = nil)
          check_host_only(@host)
          @wavellite_tls = !!tls
          @tls = nil
          @port = (port || (@wavellite_tls ? 443 : 80)).to_i
        end

        private def wavellite_external_fetch(request : HTTP::Request) : HTTP::Client::Response
          set_defaults(request)
          run_before_request_callbacks(request)

          scheme = (@wavellite_tls || @port == 443) ? "https" : "http"
          default_port = (scheme == "https" && @port == 443) || (scheme == "http" && @port == 80)
          port_part = default_port ? "" : ":#{@port}"
          res_path = request.resource.starts_with?('/') ? request.resource : "/#{request.resource}"
          full_url = "#{scheme}://#{@host}#{port_part}#{res_path}"

          forbidden = {"host", "user-agent", "connection", "content-length", "accept-encoding", "origin", "referer"}
          hdr_json = JSON.build do |jb|
            jb.array do
              request.headers.each do |k, vals|
                next if forbidden.includes?(k.downcase)
                vals.each do |v|
                  jb.array do
                    jb.string(k)
                    jb.string(v)
                  end
                end
              end
            end
          end

          body_bytes = if b = request.body
                         io_mem = IO::Memory.new
                         IO.copy(b, io_mem)
                         io_mem.to_slice
                       else
                         Bytes.empty
                       end

          out_status = 0
          out_hdr_ptr = Pointer(UInt8).null
          out_hdr_len = 0
          out_body_ptr = Pointer(UInt8).null
          out_body_len = 0

          rc = LibWavelliteHost.wavellite_http_fetch(
            request.method.to_unsafe, request.method.bytesize,
            full_url.to_unsafe, full_url.bytesize,
            hdr_json.to_unsafe, hdr_json.bytesize,
            body_bytes.to_unsafe, body_bytes.size,
            pointerof(out_status),
            pointerof(out_hdr_ptr), pointerof(out_hdr_len),
            pointerof(out_body_ptr), pointerof(out_body_len)
          )

          begin
            if rc != 0
              err_msg = (!out_body_ptr.null? && out_body_len > 0) ? String.new(out_body_ptr, out_body_len) : "Browser HTTP fetch failed"
              raise ::Socket::ConnectError.new("#{err_msg} (#{full_url})")
            end

            resp_headers = HTTP::Headers.new
            if !out_hdr_ptr.null? && out_hdr_len > 0
              parsed = JSON.parse(String.new(out_hdr_ptr, out_hdr_len))
              if arr = parsed.as_a?
                arr.each do |pair|
                  if p_arr = pair.as_a?
                    if p_arr.size >= 2
                      hk = p_arr[0].as_s?
                      hv = p_arr[1].as_s?
                      resp_headers.add(hk, hv) if hk && hv
                    end
                  end
                end
              end
            end

            status_enum = HTTP::Status.new(out_status)
            if HTTP::Client::Response.mandatory_body?(status_enum)
              body_str = (!out_body_ptr.null? && out_body_len > 0) ? String.new(out_body_ptr, out_body_len) : ""
              HTTP::Client::Response.new(status_enum, body: body_str, headers: resp_headers)
            else
              HTTP::Client::Response.new(status_enum, body: nil, headers: resp_headers)
            end
          ensure
            LibC.free(out_hdr_ptr.as(Void*)) unless out_hdr_ptr.null?
            LibC.free(out_body_ptr.as(Void*)) unless out_body_ptr.null?
          end
        end

        private def exec_internal(request)
          if @io.nil? && !Wavellite::VirtualNet.loopback_host?(@host)
            return wavellite_external_fetch(request)
          end
          if @wavellite_tls && Wavellite::VirtualNet.loopback_host?(@host)
            raise "Loopback HTTPS TLS is not supported in -Dwithout_openssl mode (use http://localhost:#{@port})"
          end
          previous_def(request)
        end

        private def exec_internal(request, &block : Response -> T) : T forall T
          if @io.nil? && !Wavellite::VirtualNet.loopback_host?(@host)
            resp = wavellite_external_fetch(request)
            stream_resp = if HTTP::Client::Response.mandatory_body?(resp.status)
                            HTTP::Client::Response.new(resp.status, body: nil, headers: resp.headers, body_io: IO::Memory.new(resp.body))
                          else
                            resp
                          end
            return yield stream_resp
          end
          if @wavellite_tls && Wavellite::VirtualNet.loopback_host?(@host)
            raise "Loopback HTTPS TLS is not supported in -Dwithout_openssl mode (use http://localhost:#{@port})"
          end
          previous_def(request) { |r| yield r }
        end
      end
    {% end %}

    {% if @top_level.has_constant?("HTTP") && HTTP.has_constant?("WebSocket") %}
      module Wavellite
        class BrowserWebSocketStream < IO
          @ws_id : Int32
          @state : Wavellite::ExtWebSocketRegistry::WsState
          @tx_buf = IO::Memory.new
          @tx_consumed : Int32 = 0
          @rx_buf = IO::Memory.new
          @rx_pos : Int32 = 0
          @closed : Bool = false

          def initialize(@ws_id : Int32, @state : Wavellite::ExtWebSocketRegistry::WsState)
          end

          private def encode_server_frame(opcode : Int32, payload : Bytes) : Nil
            @rx_buf.write_byte((0x80 | (opcode & 0x0f)).to_u8)
            len = payload.size
            if len < 126
              @rx_buf.write_byte(len.to_u8)
            elsif len <= 65535
              @rx_buf.write_byte(126_u8)
              @rx_buf.write_byte(((len >> 8) & 0xff).to_u8)
              @rx_buf.write_byte((len & 0xff).to_u8)
            else
              @rx_buf.write_byte(127_u8)
              8.times do |i|
                shift = (7 - i) * 8
                @rx_buf.write_byte(((len.to_u64 >> shift) & 0xff).to_u8)
              end
            end
            @rx_buf.write(payload) unless payload.empty?
          end

          def read(slice : Bytes) : Int32
            return 0 if slice.empty?
            loop do
              Wavellite::VirtualNet.poll_host_packets!
              while frame = @state.frames.shift?
                encode_server_frame(frame[0], frame[1])
              end

              avail = @rx_buf.pos.to_i32 - @rx_pos
              if avail > 0
                n = Math.min(slice.size, avail)
                (@rx_buf.buffer + @rx_pos).copy_to(slice.to_unsafe, n)
                @rx_pos += n
                if @rx_pos >= @rx_buf.pos.to_i32
                  @rx_buf.clear
                  @rx_pos = 0
                end
                return n
              end

              if err = @state.error_msg
                raise ::Socket::Error.new(err)
              end
              return 0 if @closed || @state.closed

              @state.waiters << Fiber.current
              Fiber.suspend
            end
          end

          def write(slice : Bytes) : Nil
            raise IO::Error.new("Closed WebSocket") if @closed
            return if slice.empty?
            @tx_buf.write(slice)
            drain_client_frames!
          end

          private def drain_client_frames! : Nil
            buf_ptr = @tx_buf.buffer
            total = @tx_buf.pos.to_i32
            while total - @tx_consumed >= 2
              p = buf_ptr + @tx_consumed
              rem = total - @tx_consumed
              b0 = p[0]
              b1 = p[1]
              opcode = (b0 & 0x0f).to_i32
              masked = (b1 & 0x80) != 0
              len64 = (b1 & 0x7f).to_u64
              hdr_len = 2
              if len64 == 126
                break if rem < 4
                len64 = (p[2].to_u64 << 8) | p[3].to_u64
                hdr_len = 4
              elsif len64 == 127
                break if rem < 10
                len64 = 0_u64
                8.times { |i| len64 = (len64 << 8) | p[2 + i].to_u64 }
                hdr_len = 10
              end
              mask_len = masked ? 4 : 0
              frame_total = hdr_len + mask_len + len64.to_i32
              break if rem < frame_total

              payload = Bytes.new(len64.to_i32)
              if len64 > 0
                src = p + hdr_len + mask_len
                if masked
                  mkey = p + hdr_len
                  len64.to_i32.times do |i|
                    payload[i] = src[i] ^ mkey[i & 3]
                  end
                else
                  src.copy_to(payload.to_unsafe, len64.to_i32)
                end
              end

              @tx_consumed += frame_total
              case opcode
              when 1, 2
                LibWavelliteHost.wavellite_ws_send(@ws_id, opcode, payload.to_unsafe, payload.size)
              when 8
                LibWavelliteHost.wavellite_ws_close(@ws_id)
                @closed = true
              when 9 # PING -> auto PONG
                encode_server_frame(10, payload)
                @state.wake_all!
              end
            end

            if @tx_consumed >= @tx_buf.pos.to_i32
              @tx_buf.clear
              @tx_consumed = 0
            end
          end

          def close : Nil
            return if @closed
            @closed = true
            LibWavelliteHost.wavellite_ws_close(@ws_id)
            Wavellite::ExtWebSocketRegistry.remove(@ws_id)
          end

          def closed? : Bool
            @closed
          end
        end
      end

      class ::HTTP::WebSocket::Protocol
        def self.new(host : String, path : String, port : Int32? = nil, tls : HTTP::Client::TLSContext = nil, headers : HTTP::Headers = HTTP::Headers.new, protocols : Enumerable(String)? = nil) : self
          if Wavellite::VirtualNet.loopback_host?(host)
            if tls
              raise "Loopback WebSocket TLS (wss://localhost) is not supported under -Dwithout_openssl (use ws://localhost)"
            end
            return previous_def(host, path, port, tls, headers, protocols)
          end

          Wavellite::VirtualNet.ensure_hook!
          use_tls = !!tls || port == 443
          resolved_port = port || (use_tls ? 443 : 80)
          default_p = (use_tls && resolved_port == 443) || (!use_tls && resolved_port == 80)
          port_str = default_p ? "" : ":#{resolved_port}"
          clean_path = path.empty? ? "/" : (path.starts_with?('/') ? path : "/#{path}")
          ws_url = "#{use_tls ? "wss" : "ws"}://#{host}#{port_str}#{clean_path}"
          proto_csv = protocols ? protocols.join(",") : ""

          ws_id = LibWavelliteHost.wavellite_ws_connect(ws_url.to_unsafe, ws_url.bytesize, proto_csv.to_unsafe, proto_csv.bytesize)
          if ws_id <= 0
            raise ::Socket::ConnectError.new("Failed to initiate browser WebSocket to #{ws_url}")
          end

          st = Wavellite::ExtWebSocketRegistry.register(ws_id)
          deadline = Crystal::System::Time.instant + 15.seconds
          until st.opened || st.closed
            Wavellite::VirtualNet.poll_host_packets!
            break if st.opened || st.closed
            if Crystal::System::Time.instant > deadline
              Wavellite::ExtWebSocketRegistry.remove(ws_id)
              LibWavelliteHost.wavellite_ws_close(ws_id)
              raise IO::TimeoutError.new("Timed out connecting browser WebSocket to #{ws_url}")
            end
            st.waiters << Fiber.current
            sleep(15.milliseconds)
            st.waiters.delete(Fiber.current)
          end

          if err = st.error_msg
            Wavellite::ExtWebSocketRegistry.remove(ws_id)
            raise ::Socket::ConnectError.new("#{err} (#{ws_url})")
          end
          unless st.opened
            Wavellite::ExtWebSocketRegistry.remove(ws_id)
            raise ::Socket::ConnectError.new("WebSocket closed during handshake (#{ws_url})")
          end

          stream = Wavellite::BrowserWebSocketStream.new(ws_id, st)
          new(stream, masked: true, protocol: st.protocol)
        end
      end
    {% end %}
  CRYSTAL

  class BuildCancelledError < Exception
  end

  @@wasm_runtime_initialized : Bool = false
  @@default_cache_dir : String = "/cache"
  @@stdlib_src_dir : String? = nil
  @@dso_prelude_path : String? = nil
  @@net_postlude_path : String? = nil

  @@build_start_instant : Time::Instant = Time.instant
  @@last_sub_emit_ms : Float64 = 0.0
  @@active_stage_idx : Int32 = 1
  @@active_total_stages : Int32 = 14
  @@active_stage_name : String = ""
  @@files_resolved : Int32 = 0
  @@semantic_calls : Int64 = 0_i64
  @@codegen_funs : Int32 = 0
  @@cached_units : Int32 = 0
  @@compiled_units : Int32 = 0

  def self.ensure_wasm_runtime! : Nil
    return if @@wasm_runtime_initialized
    {% unless flag?(:gc_none) || flag?(:interpreted) %}
      GC.init
    {% end %}
    Crystal.init_runtime
    dummy = "wavellite_compiler".to_unsafe
    argv = pointerof(dummy)
    LibCrystalCompilerMain.__crystal_main(1, argv)
    LLVM.init_webassembly
    @@wasm_runtime_initialized = true
  end

  def self.reset_telemetry! : Nil
    @@build_start_instant = Time.instant
    @@last_sub_emit_ms = 0.0
    @@active_stage_idx = 1
    @@active_total_stages = 14
    @@active_stage_name = ""
    @@files_resolved = 0
    @@semantic_calls = 0_i64
    @@codegen_funs = 0
    @@cached_units = 0
    @@compiled_units = 0
  end

  def self.on_stage_enter(idx : Int32, total : Int32, name : String) : Nil
    @@active_stage_idx = idx
    @@active_total_stages = total
    @@active_stage_name = name
  end

  @[AlwaysInline]
  def self.check_cancel! : Nil
    if LibWavelliteExt.wavellite_ipc_is_cancelled != 0
      raise BuildCancelledError.new("Compilation cancelled by user")
    end
  end

  def self.inc_files_resolved!(delta : Int32 = 1) : Int32
    @@files_resolved &+= delta
    @@files_resolved
  end

  @[AlwaysInline]
  def self.tick_semantic_call! : Bool
    @@semantic_calls &+= 1
    (@@semantic_calls & 0xFFF_i64) == 0_i64
  end

  def self.semantic_calls : Int64
    @@semantic_calls
  end

  @[AlwaysInline]
  def self.tick_codegen_fun! : Bool
    @@codegen_funs &+= 1
    (@@codegen_funs & 0x1FF) == 0
  end

  def self.codegen_funs : Int32
    @@codegen_funs
  end

  def self.record_unit_compiled!(reused_cache : Bool) : Nil
    if reused_cache
      @@cached_units &+= 1
    else
      @@compiled_units &+= 1
    end
  end

  def self.cached_units : Int32
    @@cached_units
  end

  def self.emit_subprogress(detail : String, sub_cur : Int32 = 0, sub_tot : Int32 = 0, force : Bool = false) : Nil
    now_ms = (Time.instant - @@build_start_instant).total_milliseconds
    return if !force && (now_ms - @@last_sub_emit_ms) < 60.0
    @@last_sub_emit_ms = now_ms
    return if @@active_stage_name.empty?
    heap_mb = GC.stats.heap_size / 1024.0 / 1024.0
    encoded = "#{@@active_stage_name}|sub=#{sub_cur}/#{sub_tot}|cached=#{@@cached_units}|detail=#{detail}"
    LibWavelliteExt.wavellite_ipc_push_progress(@@active_stage_idx, @@active_total_stages, encoded.to_unsafe, -1.0, heap_mb)
  end

  struct BuildRequest
    include JSON::Serializable

    property entry : String
    property output : String = "/work/user_program.wasm"
    property cache_dir : String? = nil
    property working_dir : String? = nil
    property crystal_paths : Array(String) = [] of String
    property flags : Array(String) = [] of String
    property link_flags : String? = nil
    property release : Bool = false
    property single_module : Bool = false
    property no_codegen : Bool = false
    property web_link_kit_dir : String = "/web_link_kit"
  end

  def self.ensure_vfs!(cache_dir : String? = nil) : Nil
    resolved_cache = cache_dir.presence || @@default_cache_dir
    @@default_cache_dir = resolved_cache
    FileUtils.mkdir_p(resolved_cache)

    tmp_sub = File.join(resolved_cache, "tmp")
    FileUtils.mkdir_p(tmp_sub)
    ENV["TMPDIR"] = tmp_sub
    ENV["TMP"] = tmp_sub

    prelude_file = File.join(resolved_cache, "wavellite_dso_prelude.cr")
    File.write(prelude_file, DSO_PRELUDE_CODE)
    @@dso_prelude_path = prelude_file

    postlude_file = File.join(resolved_cache, "wavellite_net_postlude.cr")
    File.write(postlude_file, NET_POSTLUDE_CODE)
    @@net_postlude_path = postlude_file

    if (existing = @@stdlib_src_dir) && Dir.exists?(existing)
      return
    end

    len = LibC::SizeT.new(0)
    data_ptr = LibWavelliteExt.wavellite_stdlib_vfs_data(pointerof(len))
    sha_ptr = LibWavelliteExt.wavellite_stdlib_vfs_sha256
    if !data_ptr.null? && len > 0
      sha_str = sha_ptr.null? ? "embedded" : String.new(sha_ptr)
      Crystal::VirtualFS.register_embedded_stdlib(Slice.new(data_ptr, len.to_i), sha_str)
      if std_dir = Crystal::VirtualFS.ensure_stdlib_dir(resolved_cache)
        overlay_pure_crystal_digests(std_dir)
        @@stdlib_src_dir = std_dir
      end
    end
  end

  STDLIB_DIGEST_MD5_CR = <<-'CRYSTAL'
    require "./digest"

    {% if flag?(:without_openssl) %}
      require "crystal/digest/md5"

      class Digest::MD5 < ::Crystal::Digest::MD5
        extend ::Digest::ClassMethods

        protected def copy_from_md5(other : MD5)
          @i = other.@i
          @buf = other.@buf
          @in = other.@in
          @finished = other.@finished
        end

        def dup : MD5
          c = MD5.new
          c.copy_from_md5(self)
          c
        end
      end
    {% else %}
      require "openssl/digest"

      class Digest::MD5 < ::OpenSSL::Digest
        extend ClassMethods

        def initialize
          super("MD5")
        end

        protected def initialize(ctx : LibCrypto::EVP_MD_CTX)
          super("MD5", ctx)
        end

        def dup
          self.class.new(dup_ctx)
        end
      end
    {% end %}
  CRYSTAL

  STDLIB_DIGEST_SHA1_CR = <<-'CRYSTAL'
    require "./digest"

    {% if flag?(:without_openssl) %}
      require "crystal/digest/sha1"

      class Digest::SHA1 < ::Crystal::Digest::SHA1
        extend ::Digest::ClassMethods

        protected def copy_from_sha1(other : SHA1)
          @intermediate_hash = other.@intermediate_hash
          @length_low = other.@length_low
          @length_high = other.@length_high
          @message_block_index = other.@message_block_index
          @message_block = other.@message_block
          @finished = other.@finished
        end

        def dup : SHA1
          c = SHA1.new
          c.copy_from_sha1(self)
          c
        end
      end
    {% else %}
      require "openssl/digest"

      class Digest::SHA1 < ::OpenSSL::Digest
        extend ClassMethods

        def initialize
          super("SHA1")
        end

        protected def initialize(ctx : LibCrypto::EVP_MD_CTX)
          super("SHA1", ctx)
        end

        def dup
          self.class.new(dup_ctx)
        end
      end
    {% end %}
  CRYSTAL

  STDLIB_DIGEST_SHA256_CR = <<-'CRYSTAL'
    require "./digest"

    {% if flag?(:without_openssl) %}
      class Digest::SHA256 < ::Digest
        extend ::Digest::ClassMethods

        K = StaticArray[
          0x428a2f98_u32, 0x71374491_u32, 0xb5c0fbcf_u32, 0xe9b5dba5_u32,
          0x3956c25b_u32, 0x59f111f1_u32, 0x923f82a4_u32, 0xab1c5ed5_u32,
          0xd807aa98_u32, 0x12835b01_u32, 0x243185be_u32, 0x550c7dc3_u32,
          0x72be5d74_u32, 0x80deb1fe_u32, 0x9bdc06a7_u32, 0xc19bf174_u32,
          0xe49b69c1_u32, 0xefbe4786_u32, 0x0fc19dc6_u32, 0x240ca1cc_u32,
          0x2de92c6f_u32, 0x4a7484aa_u32, 0x5cb0a9dc_u32, 0x76f988da_u32,
          0x983e5152_u32, 0xa831c66d_u32, 0xb00327c8_u32, 0xbf597fc7_u32,
          0xc6e00bf3_u32, 0xd5a79147_u32, 0x06ca6351_u32, 0x14292967_u32,
          0x27b70a85_u32, 0x2e1b2138_u32, 0x4d2c6dfc_u32, 0x53380d13_u32,
          0x650a7354_u32, 0x766a0abb_u32, 0x81c2c92e_u32, 0x92722c85_u32,
          0xa2bfe8a1_u32, 0xa81a664b_u32, 0xc24b8b70_u32, 0xc76c51a3_u32,
          0xd192e819_u32, 0xd6990624_u32, 0xf40e3585_u32, 0x106aa070_u32,
          0x19a4c116_u32, 0x1e376c08_u32, 0x2748774c_u32, 0x34b0bcb5_u32,
          0x391c0cb3_u32, 0x4ed8aa4a_u32, 0x5b9cca4f_u32, 0x682e6ff3_u32,
          0x748f82ee_u32, 0x78a5636f_u32, 0x84c87814_u32, 0x8cc70208_u32,
          0x90befffa_u32, 0xa4506ceb_u32, 0xbef9a3f7_u32, 0xc67178f2_u32,
        ]

        @state = StaticArray(UInt32, 8).new(0_u32)
        @buffer = StaticArray(UInt8, 64).new(0_u8)
        @buffer_len : Int32 = 0
        @total_bytes : UInt64 = 0_u64

        def initialize
          reset_impl
        end

        protected def copy_from(other : SHA256)
          @state = other.@state
          @buffer = other.@buffer
          @buffer_len = other.@buffer_len
          @total_bytes = other.@total_bytes
          @finished = other.@finished
        end

        def dup : SHA256
          c = SHA256.new
          c.copy_from(self)
          c
        end

        def digest_size : Int32
          32
        end

        private def reset_impl : Nil
          @state[0] = 0x6a09e667_u32
          @state[1] = 0xbb67ae85_u32
          @state[2] = 0x3c6ef372_u32
          @state[3] = 0xa54ff53a_u32
          @state[4] = 0x510e527f_u32
          @state[5] = 0x9b05688c_u32
          @state[6] = 0x1f83d9ab_u32
          @state[7] = 0x5be0cd19_u32
          @buffer_len = 0
          @total_bytes = 0_u64
        end

        private def update_impl(data : Bytes) : Nil
          return if data.empty?
          @total_bytes &+= data.size.to_u64
          idx = 0
          len = data.size

          if @buffer_len > 0
            take = Math.min(64 - @buffer_len, len)
            data[0, take].copy_to(@buffer.to_slice + @buffer_len)
            @buffer_len += take
            idx += take
            if @buffer_len == 64
              compress(@buffer.to_unsafe)
              @buffer_len = 0
            end
          end

          while idx + 64 <= len
            compress(data.to_unsafe + idx)
            idx += 64
          end

          rem = len - idx
          if rem > 0
            data[idx, rem].copy_to(@buffer.to_slice)
            @buffer_len = rem
          end
        end

        private def final_impl(dst : Bytes) : Nil
          bit_len = @total_bytes &* 8_u64
          @buffer[@buffer_len] = 0x80_u8
          @buffer_len += 1

          if @buffer_len > 56
            while @buffer_len < 64
              @buffer[@buffer_len] = 0_u8
              @buffer_len += 1
            end
            compress(@buffer.to_unsafe)
            @buffer_len = 0
          end

          while @buffer_len < 56
            @buffer[@buffer_len] = 0_u8
            @buffer_len += 1
          end

          8.times do |i|
            @buffer[56 + i] = ((bit_len >> (56 - i * 8)) & 0xff_u64).to_u8
          end
          compress(@buffer.to_unsafe)
          @buffer_len = 0

          8.times do |i|
            v = @state[i]
            base = i * 4
            dst[base] = ((v >> 24) & 0xff_u32).to_u8
            dst[base + 1] = ((v >> 16) & 0xff_u32).to_u8
            dst[base + 2] = ((v >> 8) & 0xff_u32).to_u8
            dst[base + 3] = (v & 0xff_u32).to_u8
          end
        end

        private def compress(block : UInt8*) : Nil
          w = uninitialized UInt32[64]
          16.times do |i|
            off = i * 4
            w[i] = (block[off].to_u32 << 24) |
                   (block[off + 1].to_u32 << 16) |
                   (block[off + 2].to_u32 << 8) |
                   block[off + 3].to_u32
          end

          16.upto(63) do |i|
            s0 = w[i - 15].rotate_right(7) ^ w[i - 15].rotate_right(18) ^ (w[i - 15] >> 3)
            s1 = w[i - 2].rotate_right(17) ^ w[i - 2].rotate_right(19) ^ (w[i - 2] >> 10)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
          end

          a = @state[0]
          b = @state[1]
          c = @state[2]
          d = @state[3]
          e = @state[4]
          f = @state[5]
          g = @state[6]
          h = @state[7]

          64.times do |i|
            s1 = e.rotate_right(6) ^ e.rotate_right(11) ^ e.rotate_right(25)
            ch = (e & f) ^ ((~e) & g)
            t1 = h &+ s1 &+ ch &+ K[i] &+ w[i]
            s0 = a.rotate_right(2) ^ a.rotate_right(13) ^ a.rotate_right(22)
            maj = (a & b) ^ (a & c) ^ (b & c)
            t2 = s0 &+ maj

            h = g
            g = f
            f = e
            e = d &+ t1
            d = c
            c = b
            b = a
            a = t1 &+ t2
          end

          @state[0] &+= a
          @state[1] &+= b
          @state[2] &+= c
          @state[3] &+= d
          @state[4] &+= e
          @state[5] &+= f
          @state[6] &+= g
          @state[7] &+= h
        end
      end
    {% else %}
      require "openssl/digest"

      class Digest::SHA256 < ::OpenSSL::Digest
        extend ClassMethods

        def initialize
          super("SHA256")
        end

        protected def initialize(ctx : LibCrypto::EVP_MD_CTX)
          super("SHA256", ctx)
        end

        def dup
          self.class.new(dup_ctx)
        end
      end
    {% end %}
  CRYSTAL

  STDLIB_DIGEST_SHA512_CR = <<-'CRYSTAL'
    require "./digest"

    {% if flag?(:without_openssl) %}
      class Digest::SHA512 < ::Digest
        extend ::Digest::ClassMethods

        K = StaticArray[
          0x428a2f98d728ae22_u64, 0x7137449123ef65cd_u64, 0xb5c0fbcfec4d3b2f_u64, 0xe9b5dba58189dbbc_u64,
          0x3956c25bf348b538_u64, 0x59f111f1b605d019_u64, 0x923f82a4af194f9b_u64, 0xab1c5ed5da6d8118_u64,
          0xd807aa98a3030242_u64, 0x12835b0145706fbe_u64, 0x243185be4ee4b28c_u64, 0x550c7dc3d5ffb4e2_u64,
          0x72be5d74f27b896f_u64, 0x80deb1fe3b1696b1_u64, 0x9bdc06a725c71235_u64, 0xc19bf174cf692694_u64,
          0xe49b69c19ef14ad2_u64, 0xefbe4786384f25e3_u64, 0x0fc19dc68b8cd5b5_u64, 0x240ca1cc77ac9c65_u64,
          0x2de92c6f592b0275_u64, 0x4a7484aa6ea6e483_u64, 0x5cb0a9dcbd41fbd4_u64, 0x76f988da831153b5_u64,
          0x983e5152ee66dfab_u64, 0xa831c66d2db43210_u64, 0xb00327c898fb213f_u64, 0xbf597fc7beef0ee4_u64,
          0xc6e00bf33da88fc2_u64, 0xd5a79147930aa725_u64, 0x06ca6351e003826f_u64, 0x142929670a0e6e70_u64,
          0x27b70a8546d22ffc_u64, 0x2e1b21385c26c926_u64, 0x4d2c6dfc5ac42aed_u64, 0x53380d139d95b3df_u64,
          0x650a73548baf63de_u64, 0x766a0abb3c77b2a8_u64, 0x81c2c92e47edaee6_u64, 0x92722c851482353b_u64,
          0xa2bfe8a14cf10364_u64, 0xa81a664bbc423001_u64, 0xc24b8b70d0f89791_u64, 0xc76c51a30654be30_u64,
          0xd192e819d6ef5218_u64, 0xd69906245565a910_u64, 0xf40e35855771202a_u64, 0x106aa07032bbd1b8_u64,
          0x19a4c116b8d2d0c8_u64, 0x1e376c085141ab53_u64, 0x2748774cdf8eeb99_u64, 0x34b0bcb5e19b48a8_u64,
          0x391c0cb3c5c95a63_u64, 0x4ed8aa4ae3418acb_u64, 0x5b9cca4f7763e373_u64, 0x682e6ff3d6b2b8a3_u64,
          0x748f82ee5defb2fc_u64, 0x78a5636f43172f60_u64, 0x84c87814a1f0ab72_u64, 0x8cc702081a6439ec_u64,
          0x90befffa23631e28_u64, 0xa4506cebde82bde9_u64, 0xbef9a3f7b2c67915_u64, 0xc67178f2e372532b_u64,
          0xca273eceea26619c_u64, 0xd186b8c721c0c207_u64, 0xeada7dd6cde0eb1e_u64, 0xf57d4f7fee6ed178_u64,
          0x06f067aa72176fba_u64, 0x0a637dc5a2c898a6_u64, 0x113f9804bef90dae_u64, 0x1b710b35131c471b_u64,
          0x28db77f523047d84_u64, 0x32caab7b40c72493_u64, 0x3c9ebe0a15c9bebc_u64, 0x431d67c49c100d4c_u64,
          0x4cc5d4becb3e42b6_u64, 0x597f299cfc657e2a_u64, 0x5fcb6fab3ad6faec_u64, 0x6c44198c4a475817_u64,
        ]

        @state = StaticArray(UInt64, 8).new(0_u64)
        @buffer = StaticArray(UInt8, 128).new(0_u8)
        @buffer_len : Int32 = 0
        @total_low : UInt64 = 0_u64
        @total_high : UInt64 = 0_u64

        def initialize
          reset_impl
        end

        protected def copy_from(other : SHA512)
          @state = other.@state
          @buffer = other.@buffer
          @buffer_len = other.@buffer_len
          @total_low = other.@total_low
          @total_high = other.@total_high
          @finished = other.@finished
        end

        def dup : SHA512
          c = SHA512.new
          c.copy_from(self)
          c
        end

        def digest_size : Int32
          64
        end

        private def reset_impl : Nil
          @state[0] = 0x6a09e667f3bcc908_u64
          @state[1] = 0xbb67ae8584caa73b_u64
          @state[2] = 0x3c6ef372fe94f82b_u64
          @state[3] = 0xa54ff53a5f1d36f1_u64
          @state[4] = 0x510e527fade682d1_u64
          @state[5] = 0x9b05688c2b3e6c1f_u64
          @state[6] = 0x1f83d9abfb41bd6b_u64
          @state[7] = 0x5be0cd19137e2179_u64
          @buffer_len = 0
          @total_low = 0_u64
          @total_high = 0_u64
        end

        private def update_impl(data : Bytes) : Nil
          return if data.empty?
          bits = data.size.to_u64 &* 8_u64
          new_low = @total_low &+ bits
          @total_high &+= 1_u64 if new_low < @total_low
          @total_high &+= (data.size.to_u64 >> 61)
          @total_low = new_low

          idx = 0
          len = data.size

          if @buffer_len > 0
            take = Math.min(128 - @buffer_len, len)
            data[0, take].copy_to(@buffer.to_slice + @buffer_len)
            @buffer_len += take
            idx += take
            if @buffer_len == 128
              compress(@buffer.to_unsafe)
              @buffer_len = 0
            end
          end

          while idx + 128 <= len
            compress(data.to_unsafe + idx)
            idx += 128
          end

          rem = len - idx
          if rem > 0
            data[idx, rem].copy_to(@buffer.to_slice)
            @buffer_len = rem
          end
        end

        private def final_impl(dst : Bytes) : Nil
          @buffer[@buffer_len] = 0x80_u8
          @buffer_len += 1

          if @buffer_len > 112
            while @buffer_len < 128
              @buffer[@buffer_len] = 0_u8
              @buffer_len += 1
            end
            compress(@buffer.to_unsafe)
            @buffer_len = 0
          end

          while @buffer_len < 112
            @buffer[@buffer_len] = 0_u8
            @buffer_len += 1
          end

          8.times do |i|
            @buffer[112 + i] = ((@total_high >> (56 - i * 8)) & 0xff_u64).to_u8
            @buffer[120 + i] = ((@total_low >> (56 - i * 8)) & 0xff_u64).to_u8
          end
          compress(@buffer.to_unsafe)
          @buffer_len = 0

          8.times do |i|
            v = @state[i]
            base = i * 8
            8.times do |j|
              dst[base + j] = ((v >> (56 - j * 8)) & 0xff_u64).to_u8
            end
          end
        end

        private def compress(block : UInt8*) : Nil
          w = uninitialized UInt64[80]
          16.times do |i|
            off = i * 8
            w[i] = (block[off].to_u64 << 56) |
                   (block[off + 1].to_u64 << 48) |
                   (block[off + 2].to_u64 << 40) |
                   (block[off + 3].to_u64 << 32) |
                   (block[off + 4].to_u64 << 24) |
                   (block[off + 5].to_u64 << 16) |
                   (block[off + 6].to_u64 << 8) |
                   block[off + 7].to_u64
          end

          16.upto(79) do |i|
            s0 = w[i - 15].rotate_right(1) ^ w[i - 15].rotate_right(8) ^ (w[i - 15] >> 7)
            s1 = w[i - 2].rotate_right(19) ^ w[i - 2].rotate_right(61) ^ (w[i - 2] >> 6)
            w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
          end

          a = @state[0]
          b = @state[1]
          c = @state[2]
          d = @state[3]
          e = @state[4]
          f = @state[5]
          g = @state[6]
          h = @state[7]

          80.times do |i|
            s1 = e.rotate_right(14) ^ e.rotate_right(18) ^ e.rotate_right(41)
            ch = (e & f) ^ ((~e) & g)
            t1 = h &+ s1 &+ ch &+ K[i] &+ w[i]
            s0 = a.rotate_right(28) ^ a.rotate_right(34) ^ a.rotate_right(39)
            maj = (a & b) ^ (a & c) ^ (b & c)
            t2 = s0 &+ maj

            h = g
            g = f
            f = e
            e = d &+ t1
            d = c
            c = b
            b = a
            a = t1 &+ t2
          end

          @state[0] &+= a
          @state[1] &+= b
          @state[2] &+= c
          @state[3] &+= d
          @state[4] &+= e
          @state[5] &+= f
          @state[6] &+= g
          @state[7] &+= h
        end
      end
    {% else %}
      require "openssl/digest"

      class Digest::SHA512 < ::OpenSSL::Digest
        extend ClassMethods

        def initialize
          super("SHA512")
        end

        protected def initialize(ctx : LibCrypto::EVP_MD_CTX)
          super("SHA512", ctx)
        end

        def dup
          self.class.new(dup_ctx)
        end
      end
    {% end %}
  CRYSTAL

  private def self.overlay_pure_crystal_digests(std_dir : String) : Nil
    digest_dir = File.join(std_dir, "digest")
    Dir.mkdir_p(digest_dir)
    File.write(File.join(digest_dir, "md5.cr"), STDLIB_DIGEST_MD5_CR)
    File.write(File.join(digest_dir, "sha1.cr"), STDLIB_DIGEST_SHA1_CR)
    File.write(File.join(digest_dir, "sha256.cr"), STDLIB_DIGEST_SHA256_CR)
    File.write(File.join(digest_dir, "sha512.cr"), STDLIB_DIGEST_SHA512_CR)
  end

  def self.invoke_lld(args : Array(String)) : Tuple(Int32, String)
    c_ptrs = Pointer(LibC::Char*).malloc(args.size)
    args.each_with_index do |s, idx|
      c_ptrs[idx] = s.to_unsafe
    end
    diag_buf = Bytes.new(65536)
    rc = LibWavelliteExt.wavellite_lld_link(
      args.size.to_i32,
      c_ptrs,
      diag_buf.to_unsafe.as(LibC::Char*),
      diag_buf.size.to_i32
    )
    msg_len = diag_buf.index(0_u8) || diag_buf.size
    msg = msg_len > 0 ? String.new(diag_buf[0, msg_len]).strip : ""
    {rc.to_i32, msg}
  end

  private def self.emit_diagnostic(payload : String) : Nil
    LibWavelliteExt.wavellite_ipc_push_diag(payload.to_unsafe)
  end

  private def self.emit_code_error(err : Crystal::CodeError, severity : String = "error") : Nil
    err.color = false
    err.error_trace = false
    concise_str = err.to_s

    err.error_trace = true
    frames_json = err.to_json
    all_frames = JSON.parse(frames_json).as_a? || [] of JSON::Any
    primary = all_frames.last? || all_frames.first?

    file_str = primary.try(&.["file"]?.try(&.as_s?)) || err.true_filename
    line_num = primary.try(&.["line"]?.try(&.as_i?)) || 1
    col_num = primary.try(&.["column"]?.try(&.as_i?)) || 1
    span_sz = primary.try(&.["size"]?.try(&.as_i?)) || 0
    msg_str = primary.try(&.["message"]?.try(&.as_s?)) || err.message || "Compilation error"

    tail_frames = all_frames.size > 10 ? all_frames[-10..] : all_frames
    formatted_str = String.build do |sio|
      sio << concise_str.byte_slice(0, Math.min(concise_str.bytesize, 8192))
      if tail_frames.size > 1
        sio << "\n\n--- Call Trace (innermost #{tail_frames.size} of #{all_frames.size} frames) ---"
        tail_frames.each do |fr|
          ff = fr["file"]?.try(&.as_s?) || "?"
          fl = fr["line"]?.try(&.as_i?) || 0
          fm = (fr["message"]?.try(&.as_s?) || "").lines.first? || ""
          sio << "\n  in " << ff << ':' << fl
          sio << " — " << fm[0, Math.min(fm.size, 220)] unless fm.empty?
        end
      end
    end

    json_str = JSON.build do |jb|
      jb.object do
        jb.field "severity", severity
        jb.field "file", file_str
        jb.field "line", line_num
        jb.field "column", col_num
        jb.field "size", span_sz
        jb.field "message", msg_str[0, Math.min(msg_str.size, 600)]
        jb.field "formatted", formatted_str
        jb.field "frames" do
          jb.raw(tail_frames.to_json)
        end
      end
    end
    emit_diagnostic(json_str)
  end

  private def self.emit_plain_error(message : String, file : String = "", line : Int32 = 0, severity : String = "error") : Nil
    json_str = JSON.build do |jb|
      jb.object do
        jb.field "severity", severity
        jb.field "file", file
        jb.field "line", line
        jb.field "column", 1
        jb.field "size", 0
        jb.field "message", message
        jb.field "formatted", message
        jb.field "frames" do
          jb.array { }
        end
      end
    end
    emit_diagnostic(json_str)
  end

  private def self.link_side_module(
    object_names : Array(String),
    output_filename : String,
    req : BuildRequest,
  ) : Nil
    FileUtils.mkdir_p(File.dirname(output_filename))

    kit_dir = req.web_link_kit_dir
    unless File.exists?(File.join(kit_dir, "libgc.a"))
      if File.exists?("/web_link_kit/nothreads/libgc.a")
        kit_dir = "/web_link_kit/nothreads"
      elsif File.exists?("/web_link_kit/libgc.a")
        kit_dir = "/web_link_kit"
      else
        raise Crystal::CompilerError.new("WebAssembly runtime link kit (libgc.a) not found in #{req.web_link_kit_dir}", :FAILURE)
      end
    end

    lld_argv = [
      "wasm-ld",
      "-o", output_filename,
      "-Bdynamic",
      "--Bsymbolic",
      "--gc-sections",
      "--export=__wasm_call_ctors",
      "--export-if-defined=__wasm_apply_data_relocs",
      "--export=__wavellite_user_entry",
      "--export-if-defined=__wavellite_on_frame_tick",
      "--export-if-defined=__crystal_wasm_fiber_trampoline",
      "--export-if-defined=__crystal_wasm_fiber_swap",
      "--export-if-defined=main",
      "--export-if-defined=__main_argc_argv",
      "--export-if-defined=fflush",
      "--export-if-defined=__start_em_asm",
      "--export-if-defined=__stop_em_asm",
      "--export-if-defined=__start_em_lib_deps",
      "--export-if-defined=__stop_em_lib_deps",
      "--export-if-defined=__start_em_js",
      "--export-if-defined=__stop_em_js",
      "--allow-multiple-definition",
      "--unresolved-symbols=import-dynamic",
      "-shared",
      "--no-export-dynamic",
      "--stack-first",
    ]
    # Note: Do NOT pass `--strip-debug` before Binaryen runs in `wavellite_compiler.worker.js`,
    # because Binaryen's `asyncify-removelist` relies on the Wasm `name` custom section!
    lld_argv.concat(object_names)

    ["libgc.a", "libpcre2-8.a", "libz.a", "libyaml.a", "libraylib.a", "libraygui.a", "libADLMIDI.a"].each do |ar_name|
      ar_path = File.join(kit_dir, ar_name)
      lld_argv << ar_path if File.exists?(ar_path)
    end

    if lf = req.link_flags.presence
      lld_argv.concat(Process.parse_arguments(lf))
    end

    lld_argv.concat([
      "-mllvm", "-combiner-global-alias-analysis=false",
      "-mllvm", "-wasm-enable-sjlj",
      "-mllvm", "-wasm-use-legacy-eh",
      "-mllvm", "-disable-lsr",
      "-mllvm", "-exception-model=wasm",
    ])

    rc, diag = invoke_lld(lld_argv)
    unless rc == 0
      raise Crystal::CompilerError.new("In-browser wasm-ld failed (exit #{rc}):\n#{diag}", :FAILURE)
    end
  end

  def self.execute_build(req_json : String) : Int32
    req = BuildRequest.from_json(req_json)
    reset_telemetry!
    check_cancel!
    ensure_vfs!(req.cache_dir)

    prev_cpath = ENV["CRYSTAL_PATH"]?
    prev_ccache = ENV["CRYSTAL_CACHE_DIR"]?
    prev_cwd = Dir.current

    begin
      if wd = req.working_dir.presence
        Dir.cd(wd) if Dir.exists?(wd)
      end

      unit_cache = File.join(req.cache_dir.presence || @@default_cache_dir, "crystal_units")
      FileUtils.mkdir_p(unit_cache)
      ENV["CRYSTAL_CACHE_DIR"] = unit_cache
      {% if Crystal::CacheDir.class.has_method?(:instance=) %}
        Crystal::CacheDir.instance = Crystal::CacheDir.new(unit_cache)
      {% else %}
        Crystal::CacheDir.instance.reset_for_lapis! if Crystal::CacheDir.instance.responds_to?(:reset_for_lapis!)
      {% end %}

      cpaths = req.crystal_paths.dup
      cpaths << Dir.current unless cpaths.includes?(Dir.current)
      cpaths << "src" if Dir.exists?("src") && !cpaths.includes?("src")
      cpaths << "lib" if Dir.exists?("lib") && !cpaths.includes?("lib")
      if vfs_src = @@stdlib_src_dir
        cpaths << vfs_src unless cpaths.includes?(vfs_src)
      end
      ENV["CRYSTAL_PATH"] = cpaths.join(Process::PATH_DELIMITER)

      entry_abs = File.expand_path(req.entry)
      unless File.file?(entry_abs)
        emit_plain_error("Entry file not found: #{entry_abs}", req.entry, 1)
        return 1
      end

      compiler = Crystal::Compiler.new
      compiler.color = false
      compiler.show_error_trace = true
      compiler.cleanup = false
      compiler.n_threads = 1
      compiler.no_codegen = req.no_codegen

      default_flags = ["wasm_side_module", "without_iconv", "without_openssl"]
      merged_flags = req.flags.dup
      default_flags.each { |df| merged_flags << df unless merged_flags.includes?(df) }
      compiler.flags.concat(merged_flags)

      compiler.link_flags = req.link_flags
      compiler.mattr = "+mutable-globals,+bulk-memory,+sign-ext,+nontrapping-fptoint"
      compiler.debug = Crystal::Debug::None
      compiler.codegen_target = Crystal::Codegen::Target.new("wasm32-unknown-emscripten")

      if req.release
        compiler.release!
      elsif req.single_module
        compiler.single_module = true
      end

      out_io = IO::Memory.new
      err_io = IO::Memory.new
      compiler.stdout = out_io
      compiler.stderr = err_io

      compiler.progress_tracker.on_stage = ->(idx : Int32, total : Int32, name : String, elapsed_ms : Float64, heap_mb : Float64) {
        LibWavelliteExt.wavellite_ipc_push_progress(idx, total, name.to_unsafe, elapsed_ms, heap_mb)
        nil
      }

      unless req.no_codegen
        final_out = File.expand_path(req.output)
        compiler.custom_linker = ->(prog : Crystal::Program, objs : Array(String), _out_f : String, out_d : String) {
          check_cancel!
          obj_ext = prog.codegen_target.object_extension
          resolved_objs = objs.map do |o|
            cand = (Path.new(o).absolute? || out_d.empty?) ? o : File.join(out_d, o)
            if File.file?(cand)
              cand
            elsif File.file?("#{cand}#{obj_ext}")
              "#{cand}#{obj_ext}"
            else
              cand
            end
          end
          emit_subprogress("linking #{resolved_objs.size} module(s) via wasm-ld", resolved_objs.size, resolved_objs.size, force: true)
          link_side_module(resolved_objs, final_out, req)
          nil
        }
      end

      sources = [] of Crystal::Compiler::Source
      if prelude_p = @@dso_prelude_path
        sources << Crystal::Compiler::Source.new(prelude_p, DSO_PRELUDE_CODE)
      end
      sources << Crystal::Compiler::Source.new(entry_abs, File.read(entry_abs))
      if postlude_p = @@net_postlude_path
        sources << Crystal::Compiler::Source.new(postlude_p, NET_POSTLUDE_CODE)
      end

      target_out = req.no_codegen ? "" : File.expand_path(req.output)
      compiler.compile(sources, target_out)

      compiler.warnings.infos.each do |warn_msg|
        emit_plain_error(warn_msg, req.entry, 1, "warning")
      end

      0
    rescue ex : BuildCancelledError
      EXIT_CANCELLED
    rescue ex : Crystal::CodeError
      return EXIT_CANCELLED if LibWavelliteExt.wavellite_ipc_is_cancelled != 0
      emit_code_error(ex, "error")
      1
    rescue ex : Crystal::CompilerError
      return EXIT_CANCELLED if LibWavelliteExt.wavellite_ipc_is_cancelled != 0
      emit_plain_error(ex.message || "Compiler error", req.entry, 1)
      1
    rescue ex : Exception
      return EXIT_CANCELLED if LibWavelliteExt.wavellite_ipc_is_cancelled != 0
      emit_plain_error("#{ex.class.name}: #{ex.message}", req.entry, 1)
      1
    ensure
      Dir.cd(prev_cwd) rescue nil
      if prev_cpath
        ENV["CRYSTAL_PATH"] = prev_cpath
      else
        ENV.delete("CRYSTAL_PATH")
      end
      if prev_ccache
        ENV["CRYSTAL_CACHE_DIR"] = prev_ccache
      else
        ENV.delete("CRYSTAL_CACHE_DIR")
      end
      GC.collect rescue nil
    end
  rescue ex : BuildCancelledError
    EXIT_CANCELLED
  rescue ex
    return EXIT_CANCELLED if LibWavelliteExt.wavellite_ipc_is_cancelled != 0
    emit_plain_error("Fatal compiler error: #{ex.message}")
    1
  end

  def self.format_source_to_c_json(source : String) : LibC::Char*
    json_payload = begin
      formatted = Crystal.format(source)
      JSON.build do |jb|
        jb.object do
          jb.field "ok", true
          jb.field "formatted", formatted
        end
      end
    rescue ex : Crystal::SyntaxException
      JSON.build do |jb|
        jb.object do
          jb.field "ok", false
          jb.field "message", ex.message || "Syntax error"
          jb.field "line", ex.line_number
          jb.field "column", ex.column_number
          jb.field "size", ex.size
        end
      end
    rescue ex : Exception
      JSON.build do |jb|
        jb.object do
          jb.field "ok", false
          jb.field "message", ex.message || "Format error"
          jb.field "line", 1
          jb.field "column", 1
          jb.field "size", 0
        end
      end
    end

    bytesize = json_payload.bytesize
    buf = LibC.malloc(bytesize + 1).as(UInt8*)
    return Pointer(LibC::Char).null if buf.null?
    buf.copy_from(json_payload.to_unsafe, bytesize)
    buf[bytesize] = 0_u8
    buf.as(LibC::Char*)
  end
end

fun wavellite_compiler_wasm_init_impl(cache_dir : LibC::Char*) : Int32
  WavelliteEmbeddedCompiler.ensure_wasm_runtime!
  dir_str = cache_dir.null? ? "/cache" : String.new(cache_dir)
  WavelliteEmbeddedCompiler.ensure_vfs!(dir_str)
  0
  rescue ex
    STDERR.puts "[WavelliteCompilerWasm] init failed: #{ex.message}"
    1
end

fun wavellite_compiler_wasm_build_impl(payload : LibC::Char*) : Int32
  WavelliteEmbeddedCompiler.ensure_wasm_runtime!
  req_str = payload.null? ? "{}" : String.new(payload)
  WavelliteEmbeddedCompiler.execute_build(req_str)
end

fun wavellite_compiler_wasm_format_impl(source_ptr : LibC::Char*) : LibC::Char*
  WavelliteEmbeddedCompiler.ensure_wasm_runtime!
  src = source_ptr.null? ? "" : String.new(source_ptr)
  WavelliteEmbeddedCompiler.format_source_to_c_json(src)
end

fun wavellite_compiler_version_impl : LibC::Char*
  WavelliteEmbeddedCompiler.ensure_wasm_runtime!
  WavelliteEmbeddedCompiler::VERSION_BANNER.to_unsafe
end
