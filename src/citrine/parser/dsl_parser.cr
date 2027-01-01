require "compiler/crystal/syntax"
require "./error"
require "./embedded_sdk_stubs"
require "../compiler/c_abi_compiler"
require "../compiler/macro_expander"
require "../ast/vm_context"

module Citrine
  class ParsedProgram
    property defs : Hash(String, Crystal::Def)
    property all_defs : Array(Tuple(String, Crystal::Def)) = [] of Tuple(String, Crystal::Def)
    property structs : Hash(String, Crystal::ClassDef)
    property generic_structs : Hash(String, Crystal::ClassDef)
    property modules : Hash(String, Crystal::ModuleDef)
    property generic_modules : Hash(String, Crystal::ModuleDef) = {} of String => Crystal::ModuleDef
    property type_aliases : Hash(String, Crystal::ASTNode) = {} of String => Crystal::ASTNode
    property enums : Hash(String, Crystal::EnumDef)
    property top_level_nodes : Array(Crystal::ASTNode)
    property main_loop_body : Crystal::ASTNode?
    property filename : String?
    property constants : Hash(String, Crystal::ASTNode)
    property loaded_requires : Set(String)
    property vm_contexts : Hash(String, VmContextDef)
    property active_context_name : String?
    property boot_screen : Bool = true
    property scratch_only_structs : Set(String) = Set(String).new
    property project_dir : String
    property shared_macros : Hash(String, Crystal::Macro) = {} of String => Crystal::Macro
    property shared_macro_origins : Hash(String, String) = {} of String => String
    property scanned_macro_files : Set(String) = Set(String).new
    property c_libs : Set(String) = Set(String).new
    property c_link_directives : Array(CAbiLinkDirective) = [] of CAbiLinkDirective
    property c_raw_records : Hash(String, CAbiRawRecordDef) = {} of String => CAbiRawRecordDef
    property c_raw_imports : Array(CAbiRawFunImport) = [] of CAbiRawFunImport
    property c_raw_exports : Array(CAbiRawFunExport) = [] of CAbiRawFunExport
    property c_raw_extern_vars : Array(CAbiRawExternVar) = [] of CAbiRawExternVar

    def initialize(@filename : String? = nil)
      @defs = {} of String => Crystal::Def
      @structs = {} of String => Crystal::ClassDef
      @generic_structs = {} of String => Crystal::ClassDef
      @modules = {} of String => Crystal::ModuleDef
      @enums = {} of String => Crystal::EnumDef
      @constants = {} of String => Crystal::ASTNode
      @top_level_nodes = [] of Crystal::ASTNode
      @main_loop_body = nil
      @loaded_requires = Set(String).new
      @vm_contexts = {} of String => VmContextDef
      @active_context_name = nil
      @boot_screen = true
      @project_dir = @filename ? File.dirname(File.expand_path(@filename.not_nil!)) : Dir.current
      seed_builtin_libc_aliases!
    end

    private def seed_builtin_libc_aliases!
      @c_libs << "LibC"
      {
        "LibC::Char"      => "UInt8",
        "LibC::SChar"     => "Int8",
        "LibC::UChar"     => "UInt8",
        "LibC::Short"     => "Int16",
        "LibC::UShort"    => "UInt16",
        "LibC::Int"       => "Int32",
        "LibC::UInt"      => "UInt32",
        "LibC::Long"      => "Int32",
        "LibC::ULong"     => "UInt32",
        "LibC::LongLong"  => "Int64",
        "LibC::ULongLong" => "UInt64",
        "LibC::Float"     => "Float32",
        "LibC::Double"    => "Float64",
        "LibC::SizeT"     => "UInt32",
        "LibC::SSizeT"    => "Int32",
        "LibC::PtrDiffT"  => "Int32",
        "LibC::IntPtrT"   => "Int32",
        "LibC::UIntPtrT"  => "UInt32",
        "LibC::Void"      => "Void",
      }.each do |k, v|
        @type_aliases[k] ||= Crystal::Path.new([v])
      end
    end
  end

  class DslParser
    getter filename : String?
    property current_context : VmContextDef? = nil
    property in_main_loop_parse : Bool = false
    property release_mode : Bool = false

    def initialize(@filename : String? = nil, @release_mode : Bool = false)
    end

    def parse(source : String, existing_program : ParsedProgram? = nil) : ParsedProgram
      program = existing_program || ParsedProgram.new(@filename)
      if (fn = @filename) && existing_program.nil?
        canon = File.realpath(fn) rescue fn
        program.loaded_requires << canon
      end

      begin
        parser = Crystal::Parser.new(source)
        parser.filename = @filename
        ast = parser.parse
      rescue ex : Crystal::SyntaxException
        raise ParseError.new(
          ex.message || "Crystal syntax error",
          filename: @filename,
          line_number: ex.line_number,
          column_number: ex.column_number
        )
      end

      expander = MacroExpander.new(
        @filename,
        project_dir: program.project_dir,
        macros: program.shared_macros,
        macro_origins: program.shared_macro_origins,
        scanned_macro_files: program.scanned_macro_files,
        release_mode: @release_mode
      )
      ast = expander.expand(ast)

      process_node(ast, program)
      is_sdk_stub = @filename.try { |f| f.gsub('\\', '/').includes?("/stubs/") } == true
      if !is_sdk_stub && program.vm_contexts.empty? && (program.loaded_requires.includes?("citrine") || !existing_program.nil?)
        auto_load_citrine_submodules(ast, program)
      end
      program
    end

    private def auto_load_citrine_submodules(ast : Crystal::ASTNode, program : ParsedProgram)
      src_str = ast.to_s
      if !program.loaded_requires.includes?("citrine/draw3d") &&
         !program.structs.has_key?("Model") && !program.structs.has_key?("Mesh") && !program.structs.has_key?("Material") &&
         (src_str.includes?("Citrine::Model") || src_str.includes?("Model.load") || src_str.includes?("Model.new") ||
         src_str.includes?("Citrine::Mesh") || src_str.includes?("Mesh.") ||
         src_str.includes?("Citrine::Material") || src_str.includes?("Material.") ||
         src_str.includes?("Batch3D") || src_str.includes?("TexBatch3D") || src_str.includes?("BatchFlags") ||
         src_str.includes?("BatchDescriptor3D") || src_str.includes?("TexBatchDescriptor3D") ||
         src_str.includes?("Draw3D") || src_str.includes?("BoundingBox") || src_str.includes?("Matrix4") ||
         src_str.includes?("load_model") || src_str.includes?("draw_model") || src_str.includes?("draw_3d"))
        handle_require("citrine/draw3d", program)
      end
      if !program.loaded_requires.includes?("citrine/draw2d") && !program.modules.has_key?("Draw2D") &&
         (src_str.includes?("Draw2D") || src_str.includes?("draw_rectangle_rotated") ||
         src_str.includes?("draw_rounded_rectangle"))
        handle_require("citrine/draw2d", program)
      end
      if !program.loaded_requires.includes?("citrine/overlay") &&
         !program.modules.has_key?("Overlay") && !program.modules.has_key?("Citrine::Overlay") &&
         (src_str.includes?("Overlay.") || src_str.includes?("Citrine::Overlay") || src_str.includes?("OverlayScene"))
        handle_require("citrine/overlay", program)
      end
      if !program.loaded_requires.includes?("citrine/system") &&
         !program.modules.has_key?("System") && !program.modules.has_key?("Citrine::System") &&
         (src_str.includes?("System.") || src_str.includes?("Citrine::System") ||
         src_str.includes?("Input.") || src_str.includes?("Citrine::Input"))
        handle_require("citrine/system", program)
      end
      if !program.loaded_requires.includes?("citrine/hardware/eyetoy") &&
         !program.modules.has_key?("EyeToy") && !program.modules.has_key?("Citrine::EyeToy") &&
         (src_str.includes?("EyeToy.") || src_str.includes?("EyeToy::") || src_str.includes?("Citrine::EyeToy"))
        handle_require("citrine/hardware/eyetoy", program)
      end
      if !program.loaded_requires.includes?("citrine/fs") &&
         !program.modules.has_key?("FS") && !program.structs.has_key?("BinaryReader") &&
         (src_str.includes?("FS.") || src_str.includes?("Citrine::FS") || src_str.includes?("BinaryReader"))
        handle_require("citrine/fs", program)
      end
      if !program.loaded_requires.includes?("citrine/time") &&
         !program.structs.has_key?("Time") &&
         (src_str.includes?("Time.local") || src_str.includes?("Time.utc") || src_str.includes?("Time.monotonic"))
        handle_require("citrine/time", program)
      end
      if !program.loaded_requires.includes?("citrine/physics") &&
         !program.structs.has_key?("FixedPoint") &&
         src_str.includes?("FixedPoint")
        handle_require("citrine/physics", program)
      end
      if !program.loaded_requires.includes?("citrine/audio") &&
         !program.modules.has_key?("Audio") && !program.modules.has_key?("Citrine::Audio") &&
         (src_str.includes?("PcmStream") || src_str.includes?("Audio::") || src_str.includes?("Citrine::Audio"))
        handle_require("citrine/audio", program)
      end
    end

    private def process_node(node : Crystal::ASTNode, program : ParsedProgram)
      process_top_level(node, program)
    end

    private def process_top_level(node : Crystal::ASTNode, program : ParsedProgram, namespace : Array(String) = [] of String)
      case node
      when Crystal::VisibilityModifier
        process_top_level(node.exp, program, namespace)
      when Crystal::Expressions
        pending_link_anns = [] of Crystal::Annotation
        i = 0
        while i < node.expressions.size
          child = node.expressions[i]
          if child.is_a?(Crystal::Annotation) && child.path.names.last == "Link"
            pending_link_anns << child
            i += 1
            next
          end

          if child.is_a?(Crystal::LibDef)
            process_lib_def(child, program, namespace, pending_link_anns)
            pending_link_anns.clear
            i += 1
            next
          elsif !child.is_a?(Crystal::Annotation) && !child.is_a?(Crystal::Nop)
            pending_link_anns.clear
          end

          if child.is_a?(Crystal::Annotation) && (child.path.to_s == "ScratchOnly" || child.path.to_s == "NoHeapEscape")
            if (next_c = node.expressions[i + 1]?) && next_c.is_a?(Crystal::ClassDef)
              sname = next_c.name.to_s
              program.scratch_only_structs << sname
              unless namespace.empty?
                (0...namespace.size).each do |ni|
                  program.scratch_only_structs << (namespace[ni..-1] + [sname]).join("::")
                end
              end
            end
            i += 1
            next
          end

          if child.is_a?(Crystal::Annotation) && child.path.to_s == "Context"
            ctx_names = child.args.map { |a| extract_name(a) }.compact
            ctx_names = ["default"] if ctx_names.empty?

            next_child = node.expressions[i + 1]?
            if next_child.is_a?(Crystal::Require)
              ctx_names.each do |cname|
                ctx = program.vm_contexts[cname] ||= VmContextDef.new(cname, (program.vm_contexts.size + 1).to_u16)
                old_ctx = @current_context
                @current_context = ctx
                handle_require(next_child.string, program)
                @current_context = old_ctx
              end
              i += 2
              next
            elsif next_child
              ctx_names.each do |cname|
                ctx = program.vm_contexts[cname] ||= VmContextDef.new(cname, (program.vm_contexts.size + 1).to_u16)
                old_ctx = @current_context
                @current_context = ctx
                process_top_level(next_child, program, namespace)
                @current_context = old_ctx
              end
              i += 2
              next
            end
          end

          process_top_level(child, program, namespace)
          i += 1
        end
      when Crystal::Def
        if namespace.empty?
          fn_names = [] of String
          if rec = node.receiver
            rec_str = rec.to_s
            fn_names << "#{rec_str}.#{node.name}"
            fn_names << "#{rec_str}::#{node.name}"
          else
            fn_names << node.name
          end
          fn_names.each do |fname|
            if ctx = @current_context
              ctx.defs[fname] = node
            end
            program.defs[fname] = node
            program.all_defs << {fname, node}
          end
        end
      when Crystal::ClassDef
        cls_names = [] of String
        cls_names << node.name.to_s
        unless namespace.empty?
          (0...namespace.size).each do |i|
            cls_names << (namespace[i..-1] + [node.name.to_s]).join("::")
          end
        end
        cls_names.uniq!
        if (tvs = node.type_vars) && !tvs.empty?
          cls_names.each do |cname|
            if existing_g = program.generic_structs[cname]?
              ex_nodes = existing_g.body.is_a?(Crystal::Expressions) ? existing_g.body.as(Crystal::Expressions).expressions : [existing_g.body].compact
              nw_nodes = node.body.is_a?(Crystal::Expressions) ? node.body.as(Crystal::Expressions).expressions : [node.body].compact
              merged_g = Crystal::ClassDef.new(
                existing_g.name,
                Crystal::Expressions.new(ex_nodes + nw_nodes),
                node.superclass || existing_g.superclass,
                existing_g.type_vars,
                existing_g.abstract? || node.abstract?,
                existing_g.struct?,
                existing_g.splat_index
              )
              program.generic_structs[cname] = merged_g
            else
              program.generic_structs[cname] = node
            end
          end
          return
        end
        cls_names.each do |cname|
          if existing = program.structs[cname]?
            existing_nodes = existing.body.is_a?(Crystal::Expressions) ? existing.body.as(Crystal::Expressions).expressions : [existing.body].compact
            new_nodes = node.body.is_a?(Crystal::Expressions) ? node.body.as(Crystal::Expressions).expressions : [node.body].compact
            merged_body = Crystal::Expressions.new(existing_nodes + new_nodes)
            merged_sc = node.superclass || existing.superclass
            merged_cls = Crystal::ClassDef.new(existing.name, merged_body, merged_sc, existing.type_vars, existing.abstract?, existing.struct?)
            if ctx = @current_context
              ctx.structs[cname] = merged_cls
            end
            program.structs[cname] = merged_cls
          else
            if ctx = @current_context
              ctx.structs[cname] = node
            end
            program.structs[cname] = node
          end
        end
        if node.body && !node.body.is_a?(Crystal::Nop)
          process_top_level(node.body, program, namespace + [node.name.to_s])
        end
      when Crystal::ModuleDef
        mod_names = [] of String
        mod_names << node.name.to_s
        unless namespace.empty?
          (0...namespace.size).each do |i|
            mod_names << (namespace[i..-1] + [node.name.to_s]).join("::")
          end
        end
        mod_names.uniq!
        if (mtvs = node.type_vars) && !mtvs.empty?
          mod_names.each do |mname|
            if existing_gm = program.generic_modules[mname]?
              ex_nodes = existing_gm.body.is_a?(Crystal::Expressions) ? existing_gm.body.as(Crystal::Expressions).expressions : [existing_gm.body].compact
              nw_nodes = node.body.is_a?(Crystal::Expressions) ? node.body.as(Crystal::Expressions).expressions : [node.body].compact
              program.generic_modules[mname] = Crystal::ModuleDef.new(
                existing_gm.name,
                Crystal::Expressions.new(ex_nodes + nw_nodes),
                existing_gm.type_vars,
                existing_gm.splat_index
              )
            else
              program.generic_modules[mname] = node
            end
          end
          return
        end
        mod_names.each do |mname|
          if existing = program.modules[mname]?
            existing_nodes = existing.body.is_a?(Crystal::Expressions) ? existing.body.as(Crystal::Expressions).expressions : [existing.body].compact
            new_nodes = node.body.is_a?(Crystal::Expressions) ? node.body.as(Crystal::Expressions).expressions : [node.body].compact
            merged_body = Crystal::Expressions.new(existing_nodes + new_nodes)
            merged_mod = Crystal::ModuleDef.new(existing.name, merged_body, existing.type_vars)
            if ctx = @current_context
              ctx.modules[mname] = merged_mod
            end
            program.modules[mname] = merged_mod
          else
            if ctx = @current_context
              ctx.modules[mname] = node
            end
            program.modules[mname] = node
          end
        end
        if node.body && !node.body.is_a?(Crystal::Nop)
          process_top_level(node.body, program, namespace + [node.name.to_s])
        end
      when Crystal::EnumDef
        ename = node.name.to_s
        enum_names = [ename]
        unless namespace.empty?
          (0...namespace.size).each do |i|
            enum_names << (namespace[i..-1] + [ename]).join("::")
          end
        end
        enum_names.uniq!
        enum_names.each do |n|
          program.enums[n] = node
        end
      when Crystal::Alias
        aname = node.name.to_s
        alias_names = [aname]
        unless namespace.empty?
          (0...namespace.size).each do |i|
            alias_names << (namespace[i..-1] + [aname]).join("::")
          end
        end
        alias_names.uniq!
        alias_names.each do |n|
          program.type_aliases[n] = node.value
        end
        target = node.value.to_s
        target_struct = program.structs[target]?
        unless target_struct
          unless namespace.empty?
            (0...namespace.size).each do |i|
              cand = (namespace[i..-1] + [target]).join("::")
              if found = program.structs[cand]?
                target_struct = found
                break
              end
            end
          end
        end
        if target_struct
          alias_names.each do |n|
            program.structs[n] = target_struct
            if ctx = @current_context
              ctx.structs[n] = target_struct
            end
          end
        end
      when Crystal::Require
        handle_require(node.string, program)
      when Crystal::Assign
        target_str = node.target.to_s
        is_const_name = target_str[0]?.try(&.uppercase?) || false
        if is_const_name
          short_name = target_str.split("::").last
          full_name = namespace.empty? ? target_str : "#{namespace.join("::")}::#{target_str}"
          program.constants[full_name] = node.value
          program.constants[short_name] = node.value
        end
        program.top_level_nodes << node if namespace.empty?
      when Crystal::Call
        if node.name == "boot_screen" && (node.obj.nil? || node.obj.to_s == "Citrine")
          if arg = node.args.first?
            if arg.is_a?(Crystal::BoolLiteral)
              program.boot_screen = arg.value
            end
          end
          program.top_level_nodes << node if namespace.empty?
          return
        elsif node.name == "main_loop" && (node.obj.nil? || node.obj.to_s == "Citrine")
          if block = node.block
            program.main_loop_body = block.body
            validate_main_loop_body(block.body)
          end
          program.top_level_nodes << node if namespace.empty?
          return
        elsif (node.name == "context" || node.name == "vm_context" || node.name == "make_vm_context") && (node.obj.nil? || node.obj.to_s == "Citrine")
          if @in_main_loop_parse
            loc = node.location
            raise ParseError.new(
              "Context declarations cannot be placed inside main_loop. Declare contexts at the top-level.",
              filename: @filename,
              line_number: loc.try(&.line_number),
              column_number: loc.try(&.column_number)
            )
          end
          ctx_name = extract_name(node.args.first?) || "default"
          ctx = program.vm_contexts[ctx_name] ||= VmContextDef.new(ctx_name, (program.vm_contexts.size + 1).to_u16)
          if node.name == "vm_context"
            program.top_level_nodes << node if namespace.empty?
            return
          end
          if block = node.block
            before_top_len = program.top_level_nodes.size
            old_ctx = @current_context
            @current_context = ctx
            process_top_level(block.body, program, namespace)
            @current_context = old_ctx
            if node.name == "make_vm_context" && namespace.empty? && program.top_level_nodes.size > before_top_len
              runtime_stmts = program.top_level_nodes[before_top_len..-1]
              program.top_level_nodes.truncate(0, before_top_len)
              wrapped_blk = Crystal::Block.new(body: Crystal::Expressions.new(runtime_stmts))
              wrapped_call = Crystal::Call.new(nil, "vm_context", node.args, wrapped_blk)
              wrapped_call.location = node.location
              program.top_level_nodes << wrapped_call
            end
          end
          return
        elsif node.name == "set_vm_context" && (node.obj.nil? || node.obj.to_s == "Citrine")
          ctx_name = extract_name(node.args.first?)
          program.active_context_name = ctx_name
          program.top_level_nodes << node if namespace.empty?
          return
        end
        program.top_level_nodes << node if namespace.empty?
      when Crystal::LibDef
        process_lib_def(node, program, namespace, [] of Crystal::Annotation)
      when Crystal::FunDef
        if body = node.body
          dnode = Crystal::Def.new(node.name, node.args.dup, body, return_type: node.return_type)
          dnode.location = node.location
          program.defs[node.name] = dnode
          program.all_defs << {node.name, dnode}
          c_sym = node.real_name.empty? ? node.name : node.real_name
          program.c_raw_exports << CAbiRawFunExport.new(
            crystal_name: node.name,
            c_symbol: c_sym,
            args: node.args.dup,
            return_type: node.return_type,
            body: body,
            node: node
          )
        end
      when Crystal::Nop, Crystal::Macro
        # Skip empty or expanded compile-time macro definitions
      else
        program.top_level_nodes << node if namespace.empty?
      end
    end

    private def validate_main_loop_body(node : Crystal::ASTNode)
      case node
      when Crystal::Expressions
        node.expressions.each { |expr| validate_main_loop_body(expr) }
      when Crystal::Call
        if (node.name == "context" || node.name == "vm_context" || node.name == "make_vm_context") && (node.obj.nil? || node.obj.to_s == "Citrine")
          loc = node.location
          raise ParseError.new(
            "Context declarations cannot be placed inside main_loop. Declare contexts at the top-level.",
            filename: @filename,
            line_number: loc.try(&.line_number),
            column_number: loc.try(&.column_number)
          )
        end
        if b = node.block
          validate_main_loop_body(b.body)
        end
      end
    end

    private def extract_name(arg : Crystal::ASTNode?) : String?
      case arg
      when Crystal::SymbolLiteral then arg.value
      when Crystal::StringLiteral then arg.value
      when Crystal::Var           then arg.name
      when Crystal::Call          then arg.name
      else                             nil
      end
    end

    private def extract_link_string(node : Crystal::ASTNode, origin_dir : String) : String?
      case node
      when Crystal::StringLiteral
        node.value
      when Crystal::StringInterpolation
        io = IO::Memory.new
        node.expressions.each do |part|
          case part
          when Crystal::StringLiteral
            io << part.value
          when Crystal::MagicConstant
            if part.name == :__DIR__
              io << origin_dir.gsub('\\', '/')
            elsif part.name == :__FILE__
              io << (@filename || "").gsub('\\', '/')
            end
          else
            io << part.to_s
          end
        end
        io.to_s
      else
        nil
      end
    end

    private def extract_string_list(arg : Crystal::ASTNode, origin_dir : String = "") : Array(String)
      if single = extract_link_string(arg, origin_dir)
        return [single]
      end
      case arg
      when Crystal::ArrayLiteral
        out = [] of String
        arg.elements.each do |el|
          if s = extract_link_string(el, origin_dir)
            out << s
          end
        end
        out
      when Crystal::TupleLiteral
        out = [] of String
        arg.elements.each do |el|
          if s = extract_link_string(el, origin_dir)
            out << s
          end
        end
        out
      else
        [] of String
      end
    end

    private def process_lib_def(
      node : Crystal::LibDef,
      program : ParsedProgram,
      namespace : Array(String),
      link_anns : Array(Crystal::Annotation),
    )
      raw_lib = node.name.names.join("::")
      full_lib = namespace.empty? ? raw_lib : "#{(namespace + [raw_lib]).join("::")}"
      program.c_libs << full_lib
      program.c_libs << raw_lib

      eff_origin = @filename || program.filename || ""
      origin_dir = (!eff_origin.empty? && !eff_origin.starts_with?("/__citrine_sdk__")) ? File.dirname(File.expand_path(eff_origin)) : program.project_dir

      link_anns.each do |ann|
        sources = [] of String
        cflags = ""
        ldflags = ""
        lib_short = ""

        ann.args.each do |parg|
          if raw_val = extract_link_string(parg, origin_dir)
            val = raw_val.strip
            if CAbiCompiler.c_or_cpp_source?(val) || CAbiCompiler.object_or_archive?(val)
              sources << val
            else
              lib_short = val
            end
          end
        end

        ann.named_args.try(&.each do |na|
          case na.name
          when "sources", "source", "files"
            sources.concat(extract_string_list(na.value, origin_dir))
          when "cflags", "flags"
            if s = extract_link_string(na.value, origin_dir)
              cflags = s
            end
          when "ldflags"
            if s = extract_link_string(na.value, origin_dir)
              ldflags = s
            end
          when "lib"
            if s = extract_link_string(na.value, origin_dir)
              lib_short = s
            end
          end
        end)

        loc = ann.location || node.location
        if !sources.empty? || !ldflags.empty? || !cflags.empty?
          program.c_link_directives << CAbiLinkDirective.new(
            lib_name: full_lib,
            sources: sources,
            cflags: cflags,
            ldflags: ldflags,
            lib_short_name: lib_short,
            origin_file: @filename || program.filename || "",
            line_number: loc.try(&.line_number) || 1,
            column_number: loc.try(&.column_number) || 1
          )
        end
      end

      items = node.body.is_a?(Crystal::Expressions) ? node.body.as(Crystal::Expressions).expressions : [node.body]
      pending_packed = false

      items.each do |raw_item|
        item = raw_item
        while item.is_a?(Crystal::VisibilityModifier)
          item = item.exp
        end

        case item
        when Crystal::Annotation
          if item.path.names.last == "Packed"
            pending_packed = true
          end
        when Crystal::CStructOrUnionDef
          fields = [] of Tuple(String, Crystal::ASTNode)
          f_items = item.body.is_a?(Crystal::Expressions) ? item.body.as(Crystal::Expressions).expressions : [item.body]
          f_items.each do |fi|
            if fi.is_a?(Crystal::TypeDeclaration)
              fields << {fi.var.to_s.gsub(/^@/, ""), fi.declared_type}
            elsif fi.is_a?(Crystal::Arg) && (rt = fi.restriction)
              fields << {fi.name, rt}
            end
          end
          rec_full = "#{full_lib}::#{item.name}"
          rec_def = CAbiRawRecordDef.new(
            lib_name: full_lib,
            short_name: item.name,
            full_name: rec_full,
            is_union: item.union?,
            is_packed: pending_packed,
            fields: fields,
            node: item
          )
          program.c_raw_records[rec_full] = rec_def
          if raw_lib != full_lib
            program.c_raw_records["#{raw_lib}::#{item.name}"] ||= rec_def
          end
          pending_packed = false
        when Crystal::FunDef
          pending_packed = false
          if body = item.body
            dnode = Crystal::Def.new(item.name, item.args.dup, body, return_type: item.return_type)
            dnode.location = item.location
            program.defs["#{full_lib}.#{item.name}"] = dnode
            program.all_defs << {"#{full_lib}.#{item.name}", dnode}
          else
            c_sym = item.real_name.empty? ? item.name : item.real_name
            program.c_raw_imports << CAbiRawFunImport.new(
              lib_name: full_lib,
              crystal_name: item.name,
              c_symbol: c_sym,
              args: item.args.dup,
              return_type: item.return_type,
              variadic: item.varargs?,
              node: item
            )
          end
        when Crystal::TypeDef
          pending_packed = false
          program.type_aliases["#{full_lib}::#{item.name}"] = item.type_spec
          if raw_lib != full_lib
            program.type_aliases["#{raw_lib}::#{item.name}"] ||= item.type_spec
          end
        when Crystal::Alias
          pending_packed = false
          program.type_aliases["#{full_lib}::#{item.name}"] = item.value
          if raw_lib != full_lib
            program.type_aliases["#{raw_lib}::#{item.name}"] ||= item.value
          end
        when Crystal::EnumDef
          pending_packed = false
          process_top_level(item, program, namespace + [raw_lib])
        when Crystal::Assign
          pending_packed = false
          t_str = item.target.to_s
          program.constants["#{full_lib}::#{t_str}"] = item.value
          if raw_lib != full_lib
            program.constants["#{raw_lib}::#{t_str}"] ||= item.value
          end
        when Crystal::ExternalVar
          pending_packed = false
          rn = item.real_name
          c_sym = (rn && !rn.empty?) ? rn : item.name
          program.c_raw_extern_vars << CAbiRawExternVar.new(
            lib_name: full_lib,
            crystal_name: item.name,
            c_symbol: c_sym,
            type_spec: item.type_spec,
            node: item
          )
        when Crystal::Nop
          # keep pending_packed across blank lines/nops
        else
          pending_packed = false
        end
      end
    end

    private def load_required_file(target_file : String, req_label : String, program : ParsedProgram)
      canon_path = File.realpath(target_file) rescue target_file
      if canon_path.gsub('\\', '/').ends_with?("/src/stubs/citrine.cr")
        program.loaded_requires << "citrine"
        return
      end
      program.loaded_requires << req_label
      return if program.loaded_requires.includes?(canon_path)
      program.loaded_requires << canon_path

      sub_source = File.read(target_file)
      sub_parser = DslParser.new(filename: target_file, release_mode: @release_mode)
      sub_parser.current_context = @current_context
      sub_parser.parse(sub_source, existing_program: program)
    end

    private def resolve_shard_require(req_name : String, program : ParsedProgram) : String?
      rel_cr = req_name.ends_with?(".cr") ? req_name : "#{req_name}.cr"
      first_seg = req_name.split('/').first

      search_starts = [] of String
      if (fn = @filename) && !fn.starts_with?("/__citrine_sdk__")
        search_starts << File.dirname(File.expand_path(fn))
      end
      search_starts << File.expand_path(program.project_dir) unless program.project_dir.empty?
      search_starts << Dir.current
      search_starts.uniq!

      visited_dirs = Set(String).new
      search_starts.each do |start_dir|
        cur = start_dir
        6.times do
          norm = cur.gsub('\\', '/')
          if visited_dirs.add?(norm)
            lib_root = File.join(cur, "lib")
            if Dir.exists?(lib_root)
              # 1. Direct shard match: `lib/<shard>/src/<req>.cr`
              direct = File.join(lib_root, first_seg, "src", rel_cr)
              return direct if File.file?(direct)

              # 2. Any installed shard exposing `src/<req>.cr` (e.g. `lib/box3d-cr/src/box3d.cr`)
              Dir.children(lib_root).sort!.each do |entry|
                cand = File.join(lib_root, entry, "src", rel_cr)
                return cand if File.file?(cand)
              end
            end
          end
          parent = File.dirname(cur)
          break if parent == cur
          cur = parent
        end
      end
      nil
    end

    private def collect_cr_files_in_dir(dir_path : String, recursive : Bool) : Array(String)
      results = [] of String
      return results unless Dir.exists?(dir_path)
      Dir.children(dir_path).sort!.each do |entry|
        full = File.join(dir_path, entry)
        if File.file?(full) && entry.ends_with?(".cr")
          results << full
        elsif recursive && Dir.exists?(full)
          results.concat(collect_cr_files_in_dir(full, true))
        end
      end
      results
    end

    private def handle_require(req_name : String, program : ParsedProgram)
      if req_name == "citrine" || req_name == "../citrine" || req_name == "../../citrine" || req_name.ends_with?("stubs/citrine") || req_name.ends_with?("stubs/citrine.cr")
        program.loaded_requires << "citrine"
        return
      end

      if ctx = @current_context
        ctx.requires << req_name
      end

      # Wildcard relative require (`require "./foo/*"` or `require "./foo/**"`)
      if req_name.starts_with?(".") && (req_name.ends_with?("/*") || req_name.ends_with?("/**"))
        base_dir = @filename ? File.dirname(@filename.not_nil!) : program.project_dir
        unless base_dir.starts_with?("/__citrine_sdk__")
          recursive = req_name.ends_with?("/**")
          sub_rel = recursive ? req_name[0...-3] : req_name[0...-2]
          dir_target = File.expand_path(sub_rel, base_dir)
          if Dir.exists?(dir_target)
            collect_cr_files_in_dir(dir_target, recursive).each do |matched|
              load_required_file(matched, matched, program)
            end
            return
          end
        end
      end

      target_file : String? = nil
      if req_name.starts_with?("citrine/") || req_name.starts_with?("opal/")
        candidates = [
          File.expand_path("../../stubs/#{req_name}.cr", __DIR__),
          File.expand_path("../../../lib/#{req_name}.cr", __DIR__),
          File.expand_path("../../../lib/#{req_name}/src/#{req_name}.cr", __DIR__),
          File.expand_path("../../../lib/opal/src/#{req_name}.cr", __DIR__),
        ]
        target_file = candidates.find { |c| File.exists?(c) }
      elsif req_name.starts_with?(".")
        base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
        rel_path = req_name.ends_with?(".cr") ? req_name : "#{req_name}.cr"
        if base_dir.starts_with?("/__citrine_sdk__/stubs")
          norm_parts = [] of String
          "#{base_dir}/#{rel_path}".split('/').each do |seg|
            next if seg.empty? || seg == "."
            if seg == ".."
              norm_parts.pop?
            else
              norm_parts << seg
            end
          end
          norm_virtual = "/" + norm_parts.join("/")
          if norm_virtual.starts_with?("/__citrine_sdk__/stubs/")
            req_name = norm_virtual.lchop("/__citrine_sdk__/stubs/").sub(/\.cr\z/, "")
          end
        else
          candidate = File.expand_path(rel_path, base_dir)
          target_file = candidate if File.file?(candidate)
        end
      else
        if @filename && !@filename.not_nil!.starts_with?("/__citrine_sdk__")
          base_dir = File.dirname(@filename.not_nil!)
          rel_path = req_name.ends_with?(".cr") ? req_name : "#{req_name}.cr"
          candidate = File.expand_path(rel_path, base_dir)
          target_file = candidate if File.file?(candidate)
        end
        target_file ||= resolve_shard_require(req_name, program)
      end

      if target_file && File.file?(target_file)
        load_required_file(target_file, req_name, program)
      elsif embedded_src = EmbeddedSdkStubs.source_for(req_name)
        clean_req = req_name.gsub('\\', '/').sub(/\.cr\z/, "")
        virtual_path = "/__citrine_sdk__/stubs/#{clean_req}.cr"
        return if program.loaded_requires.includes?(clean_req) || program.loaded_requires.includes?(virtual_path)
        program.loaded_requires << clean_req
        program.loaded_requires << virtual_path

        sub_parser = DslParser.new(filename: virtual_path, release_mode: @release_mode)
        sub_parser.current_context = @current_context
        sub_parser.parse(embedded_src, existing_program: program)
      end
    end
  end
end
