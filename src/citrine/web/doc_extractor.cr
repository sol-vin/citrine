# =============================================================================
# Citrine AST Documentation Extractor (`Citrine::DocExtractor`)
# =============================================================================
# Pure-Crystal documentation generator powered by `Crystal::Parser` (`wants_doc = true`).
# Powers BOTH:
#   1. Live in-browser documentation for the active PlayStation 2 game project
#      inside `citrine_studio.wasm` (`citrine_studio_wasm_extract_docs`), and
#   2. Build-time Citrine SDK API Reference (`src/stubs/**/*.cr` + `citrine/tools`)
#      via `scripts/generate_citrine_docs.cr`.
# =============================================================================

require "json"
require "compiler/crystal/syntax"

module Citrine
  module DocExtractor
    struct MethodDoc
      include JSON::Serializable

      property name : String
      property signature : String
      property return_type : String
      property kind : String # "instance" | "class" | "constructor" | "macro"
      property doc : String
      property summary : String
      property file : String
      property line : Int32

      def initialize(
        @name : String,
        @signature : String,
        @return_type : String = "",
        @kind : String = "instance",
        @doc : String = "",
        @summary : String = "",
        @file : String = "",
        @line : Int32 = 1,
      )
      end
    end

    struct PropertyDoc
      include JSON::Serializable

      property name : String
      property access : String # "property" | "getter" | "setter" | "field"
      property type_name : String
      property default_value : String
      property doc : String
      property file : String
      property line : Int32

      def initialize(
        @name : String,
        @access : String,
        @type_name : String = "",
        @default_value : String = "",
        @doc : String = "",
        @file : String = "",
        @line : Int32 = 1,
      )
      end
    end

    struct ConstantDoc
      include JSON::Serializable

      property name : String
      property value : String
      property doc : String
      property file : String
      property line : Int32

      def initialize(
        @name : String,
        @value : String = "",
        @doc : String = "",
        @file : String = "",
        @line : Int32 = 1,
      )
      end
    end

    class TypeDoc
      include JSON::Serializable

      property full_name : String
      property short_name : String
      property kind : String # "module" | "class" | "struct" | "enum" | "record" | "alias" | "annotation" | "script"
      property superclass : String = ""
      property require_path : String = ""
      property doc : String = ""
      property summary : String = ""
      property file : String = ""
      property line : Int32 = 1
      property includes : Array(String) = [] of String
      property extends : Array(String) = [] of String
      property constants : Array(ConstantDoc) = [] of ConstantDoc
      property properties : Array(PropertyDoc) = [] of PropertyDoc
      property constructors : Array(MethodDoc) = [] of MethodDoc
      property class_methods : Array(MethodDoc) = [] of MethodDoc
      property instance_methods : Array(MethodDoc) = [] of MethodDoc
      property macros : Array(MethodDoc) = [] of MethodDoc

      def initialize(@full_name : String, @short_name : String, @kind : String)
      end
    end

    struct MarkdownPageDoc
      include JSON::Serializable

      property id : String
      property title : String
      property file : String
      property category : String
      property content : String

      def initialize(@id : String, @title : String, @file : String, @category : String, @content : String)
      end
    end

    struct ParseWarningDoc
      include JSON::Serializable

      property file : String
      property line : Int32
      property column : Int32
      property message : String

      def initialize(@file : String, @line : Int32, @column : Int32, @message : String)
      end
    end

    class GameMetadataSummary
      include JSON::Serializable

      property window_title : String = ""
      property window_width : Int32 = 640
      property window_height : Int32 = 448
      property target_fps : Int32 = 60
      property requires : Array(String) = [] of String
      property referenced_assets : Array(String) = [] of String
      property macro_tools : Array(String) = [] of String
      property source_files_count : Int32 = 0
      property total_lines_of_code : Int32 = 0

      def initialize
      end
    end

    struct ProjectDocsBundle
      include JSON::Serializable

      property ok : Bool = true
      property project_name : String
      property overview_markdown : String
      property game_meta : GameMetadataSummary
      property pages : Array(MarkdownPageDoc)
      property types : Array(TypeDoc)
      property warnings : Array(ParseWarningDoc)

      def initialize(
        @project_name : String,
        @overview_markdown : String,
        @game_meta : GameMetadataSummary,
        @pages : Array(MarkdownPageDoc),
        @types : Array(TypeDoc),
        @warnings : Array(ParseWarningDoc),
      )
      end
    end

    def self.first_summary_line(doc : String) : String
      return "" if doc.empty?
      doc.each_line do |raw|
        line = raw.strip
        next if line.empty? || line.starts_with?("#") || line.starts_with?("```") || line.starts_with?("<") || line.starts_with?("---")
        cleaned = line.gsub(/\*\*([^*]+)\*\*/, "\\1").gsub(/`([^`]+)`/, "\\1").strip
        next if cleaned.empty?
        return cleaned.size > 160 ? "#{cleaned[0, 157]}..." : cleaned
      end
      ""
    end

    # Extracts any leading `# ...` banner block from the top of an entry `.cr` file
    # (converting `# =====` ASCII dividers into clean Markdown) so games like
    # `01_hello_world` .. `24_font_explorer` automatically have rich overview docs!
    def self.extract_leading_file_banner(source : String) : String
      lines = source.lines
      collected = [] of String
      started = false

      lines.each do |raw|
        s = raw.strip
        if !started
          next if s.empty? || s.starts_with?("require ") || s.starts_with?("# citrine:")
          if s.starts_with?("#")
            started = true
          else
            break
          end
        end

        if started
          if s.starts_with?("#")
            body = s[1..].lstrip
            # Skip pure `======` or `------` decorative border lines
            next if body.matches?(/\A[=\-*~]{6,}\z/)
            collected << (raw.lstrip.starts_with?("# ") ? raw.lstrip[2..] : body)
          elsif s.empty? && !collected.empty?
            # Stop at blank line if followed by code on next non-empty line, or keep paragraph break
            collected << ""
          else
            break
          end
        end
      end

      while !collected.empty? && collected.last.strip.empty?
        collected.pop
      end
      collected.join("\n").strip
    end

    private class AstExtractor
      getter types : Hash(String, TypeDoc)
      getter meta : GameMetadataSummary

      def initialize(@rel_file : String, @require_hint : String = "")
        @types = Hash(String, TypeDoc).new
        @meta = GameMetadataSummary.new
        @ns_stack = [] of String
      end

      def ingest_existing!(shared_types : Hash(String, TypeDoc), shared_meta : GameMetadataSummary)
        @types = shared_types
        @meta = shared_meta
      end

      def process(node : Crystal::ASTNode) : Nil
        case node
        when Crystal::Expressions
          node.expressions.each { |e| process(e) }
        when Crystal::Require
          req_str = node.string
          @meta.requires << req_str unless @meta.requires.includes?(req_str)
        when Crystal::ModuleDef
          enter_type(node.name, "module", "", node.doc, node.location) do |td|
            process_body(td, node.body)
          end
        when Crystal::ClassDef
          kind = node.struct? ? "struct" : "class"
          sup = node.superclass.try(&.to_s) || ""
          enter_type(node.name, kind, sup, node.doc, node.location) do |td|
            process_body(td, node.body)
          end
        when Crystal::EnumDef
          enter_type(node.name, "enum", node.base_type.try(&.to_s) || "", node.doc, node.location) do |td|
            node.members.each do |mem|
              case mem
              when Crystal::Arg
                val = mem.default_value.try(&.to_s) || ""
                mdoc = clean_doc(mem.doc)
                next if nodoc?(mdoc)
                td.constants << ConstantDoc.new(
                  name: mem.name,
                  value: val,
                  doc: mdoc,
                  file: @rel_file,
                  line: loc_line(mem.location)
                )
              when Crystal::Def
                record_def(td, mem)
              end
            end
          end
        when Crystal::AnnotationDef
          enter_type(node.name, "annotation", "", node.doc, node.location) { }
        when Crystal::Alias
          mdoc = clean_doc(node.doc)
          unless nodoc?(mdoc)
            full, short = resolve_name(node.name)
            td = get_or_create_type(full, short, "alias", node.location)
            td.superclass = node.value.to_s
            apply_doc(td, mdoc)
          end
        when Crystal::Include
          if cur = current_type
            inc = node.name.to_s
            cur.includes << inc unless cur.includes.includes?(inc)
          end
        when Crystal::Extend
          if cur = current_type
            ext = node.name.to_s
            cur.extends << ext unless cur.extends.includes?(ext)
          end
        when Crystal::Def
          target = current_type || top_level_script_type(node.location)
          record_def(target, node)
        when Crystal::Macro
          target = current_type || top_level_script_type(node.location)
          record_macro(target, node)
        when Crystal::Assign
          if node.target.is_a?(Crystal::Path)
            mdoc = clean_doc(node.doc)
            unless nodoc?(mdoc)
              cname = node.target.to_s
              val_s = compact_expr_str(node.value)
              if cur = current_type
                cur.constants << ConstantDoc.new(cname, val_s, mdoc, @rel_file, loc_line(node.location))
              else
                tl = top_level_script_type(node.location)
                tl.constants << ConstantDoc.new(cname, val_s, mdoc, @rel_file, loc_line(node.location))
              end
            end
          end
          scan_metadata_expr(node.value)
        when Crystal::MacroIf
          process(node.then) unless node.then.is_a?(Crystal::Nop)
          process(node.else) unless node.else.is_a?(Crystal::Nop)
        when Crystal::Call
          inspect_call(node)
        else
          scan_metadata_expr(node)
        end
      end

      private def process_body(td : TypeDoc, body : Crystal::ASTNode) : Nil
        if body.is_a?(Crystal::Expressions)
          body.expressions.each { |e| process(e) }
        else
          process(body)
        end
      end

      private def current_type : TypeDoc?
        return nil if @ns_stack.empty?
        full = @ns_stack.join("::")
        @types[full]?
      end

      private def top_level_script_type(loc : Crystal::Location?) : TypeDoc
        td = get_or_create_type("TopLevel (#{@rel_file})", @rel_file, "script", loc)
        if td.summary.empty?
          td.summary = "Top-level game functions, macros, and constants defined in #{@rel_file}."
        end
        td
      end

      private def resolve_name(path_node : Crystal::Path | String) : Tuple(String, String)
        raw = path_node.to_s.lstrip("::")
        global = path_node.is_a?(Crystal::Path) ? path_node.global? : false
        full = if global || @ns_stack.empty?
                 raw
               else
                 "#{@ns_stack.join("::")}::#{raw}"
               end
        short = full.includes?("::") ? full.split("::").last : full
        {full, short}
      end

      private def get_or_create_type(full : String, short : String, kind : String, loc : Crystal::Location?) : TypeDoc
        if existing = @types[full]?
          if existing.kind == "module" && kind != "module"
            existing.kind = kind
          end
          if existing.require_path.empty? && !@require_hint.empty?
            existing.require_path = @require_hint
          end
          existing
        else
          td = TypeDoc.new(full, short, kind)
          td.file = @rel_file
          td.line = loc_line(loc)
          td.require_path = @require_hint
          @types[full] = td
          td
        end
      end

      private def enter_type(
        path_node : Crystal::Path,
        kind : String,
        superclass : String,
        raw_doc : String?,
        loc : Crystal::Location?,
        &block : TypeDoc -> Nil
      ) : Nil
        mdoc = clean_doc(raw_doc)
        return if nodoc?(mdoc)

        parts = path_node.names
        parts.each_with_index do |seg, idx|
          @ns_stack << seg
          if idx < parts.size - 1
            ns_full = @ns_stack.join("::")
            get_or_create_type(ns_full, seg, "module", loc)
          end
        end

        full = @ns_stack.join("::")
        short = parts.last
        td = get_or_create_type(full, short, kind, loc)
        td.superclass = superclass unless superclass.empty?
        if td.doc.empty? && !mdoc.empty?
          apply_doc(td, mdoc)
          td.file = @rel_file
          td.line = loc_line(loc)
        elsif !mdoc.empty? && !td.doc.includes?(mdoc)
          apply_doc(td, "#{td.doc}\n\n#{mdoc}")
        end

        yield td
      ensure
        parts = path_node.names
        parts.size.times { @ns_stack.pop? }
      end

      private def apply_doc(td : TypeDoc, doc : String) : Nil
        td.doc = doc
        s = DocExtractor.first_summary_line(doc)
        td.summary = s unless s.empty?
      end

      private def record_def(td : TypeDoc, node : Crystal::Def) : Nil
        return if node.visibility != Crystal::Visibility::Public
        mdoc = clean_doc(node.doc)
        return if nodoc?(mdoc)

        is_class_method = !node.receiver.nil?
        is_ctor = !is_class_method && (node.name == "initialize" || node.name == "new")
        kind = is_ctor ? "constructor" : (is_class_method ? "class" : "instance")

        args_s = String.build do |io|
          node.args.each_with_index do |a, i|
            io << ", " if i > 0
            if node.splat_index == i
              io << "*"
            end
            io << a.external_name
            if rest = a.restriction
              io << " : " << rest.to_s
            end
            if dv = a.default_value
              io << " = " << compact_expr_str(dv)
            end
          end
          if da = node.double_splat
            io << ", " unless node.args.empty?
            io << "**" << da.name
          end
          if ba = node.block_arg
            io << ", " unless node.args.empty? && node.double_splat.nil?
            io << "&" << ba.name
            if br = ba.restriction
              io << " : " << br.to_s
            end
          elsif node.block_arity
            io << ", " unless node.args.empty? && node.double_splat.nil?
            io << "&block"
          end
        end

        ret_s = node.return_type.try(&.to_s) || ""
        prefix = is_class_method ? "self." : ""
        call_name = is_ctor ? "self.new" : "#{prefix}#{node.name}"
        sig = args_s.empty? ? call_name : "#{call_name}(#{args_s})"
        sig = "#{sig} : #{ret_s}" unless ret_s.empty? || is_ctor

        # Auto-extract `@x : Float32` instance properties from `def initialize(@x : Float32, ...)` if not already declared
        if node.name == "initialize"
          node.args.each do |a|
            if a.name != a.external_name || a.to_s.starts_with?("@")
              pname = a.name
              if !pname.empty? && td.properties.none? { |p| p.name == pname }
                # Only add if AST arg actually binds an ivar (`@foo`)
                if a.to_s.starts_with?("@")
                  td.properties << PropertyDoc.new(
                    name: pname,
                    access: "field",
                    type_name: a.restriction.try(&.to_s) || "",
                    default_value: a.default_value.try { |d| compact_expr_str(d) } || "",
                    doc: "",
                    file: @rel_file,
                    line: loc_line(a.location || node.location)
                  )
                end
              end
            end
          end
        end

        doc_entry = MethodDoc.new(
          name: is_ctor ? "new" : node.name,
          signature: sig,
          return_type: ret_s,
          kind: kind,
          doc: mdoc,
          summary: DocExtractor.first_summary_line(mdoc),
          file: @rel_file,
          line: loc_line(node.location)
        )

        case kind
        when "constructor"
          td.constructors << doc_entry
        when "class"
          td.class_methods << doc_entry
        else
          td.instance_methods << doc_entry
        end

        scan_metadata_expr(node.body)
      end

      private def record_macro(td : TypeDoc, node : Crystal::Macro) : Nil
        return if node.visibility != Crystal::Visibility::Public
        mdoc = clean_doc(node.doc)
        return if nodoc?(mdoc)

        args_s = node.args.map(&.to_s).join(", ")
        sig = args_s.empty? ? "macro #{node.name}" : "macro #{node.name}(#{args_s})"
        td.macros << MethodDoc.new(
          name: node.name,
          signature: sig,
          return_type: "",
          kind: "macro",
          doc: mdoc,
          summary: DocExtractor.first_summary_line(mdoc),
          file: @rel_file,
          line: loc_line(node.location)
        )
      end

      private def inspect_call(node : Crystal::Call) : Nil
        return if node.visibility != Crystal::Visibility::Public
        cname = node.name
        obj_s = node.obj.try(&.to_s) || ""

        # 1. `property`, `getter`, `setter`, `class_property`, `class_getter`
        if obj_s.empty? && {"property", "property?", "property!", "getter", "getter?", "getter!", "setter", "class_property", "class_getter"}.includes?(cname)
          if td = current_type
            mdoc = clean_doc(node.doc)
            return if nodoc?(mdoc)
            node.args.each do |arg|
              extract_property_arg(td, cname, arg, mdoc, node.location)
            end
          end
          return
        end

        # 2. `record Foo, a : Int32, b : String = "x"`
        if obj_s.empty? && cname == "record" && !node.args.empty?
          mdoc = clean_doc(node.doc)
          return if nodoc?(mdoc)
          first = node.args[0]
          if first.is_a?(Crystal::Path) || first.is_a?(Crystal::Call)
            full, short = resolve_name(first.to_s)
            td = get_or_create_type(full, short, "record", node.location)
            apply_doc(td, mdoc) unless mdoc.empty?
            node.args[1..].each do |farg|
              extract_property_arg(td, "getter", farg, "", farg.location || node.location)
            end
            if blk = node.block
              @ns_stack << short
              begin
                process_body(td, blk.body)
              ensure
                @ns_stack.pop?
              end
            end
          end
          return
        end

        # 3. Detect PlayStation 2 game configuration & asset calls (`Citrine.init_window`, `Texture.load`, `add_model`, `add_font`, etc.)
        inspect_metadata_call(node)

        # Recurse into call arguments & block bodies for asset/window discovery
        node.args.each { |a| scan_metadata_expr(a) }
        if blk = node.block
          scan_metadata_expr(blk.body)
        end
      end

      private def inspect_metadata_call(node : Crystal::Call) : Nil
        cname = node.name
        obj_s = node.obj.try(&.to_s) || ""

        if (obj_s == "Citrine" || obj_s.empty?) && cname == "init_window" && node.args.size >= 3
          if w = node.args[0].as?(Crystal::NumberLiteral).try(&.value.to_i?)
            @meta.window_width = w
          end
          if h = node.args[1].as?(Crystal::NumberLiteral).try(&.value.to_i?)
            @meta.window_height = h
          end
          if t = node.args[2].as?(Crystal::StringLiteral).try(&.value)
            @meta.window_title = t
          end
        elsif (obj_s == "Citrine" || obj_s.empty?) && cname == "set_target_fps" && !node.args.empty?
          if fps = node.args[0].as?(Crystal::NumberLiteral).try(&.value.to_i?)
            @meta.target_fps = fps
          end
        elsif ({"add_model", "add_font", "load_texture", "load_sound", "load_music_stream", "load_model", "load_font", "load_video"}.includes?(cname) ||
              ({"Texture", "Citrine::Texture", "Model", "Citrine::Model", "Font", "Citrine::Font", "Sound", "Citrine::Sound", "Audio", "Citrine::Audio", "Music", "Citrine::Music", "MusicStream", "Video", "Citrine::Video", "VideoStream"}.includes?(obj_s) && {"load", "open", "load_sound", "load_music_stream", "load_texture", "load_model", "load_font"}.includes?(cname))) &&
              !node.args.empty?
          if p = node.args[0].as?(Crystal::StringLiteral).try(&.value)
            @meta.referenced_assets << p unless @meta.referenced_assets.includes?(p)
          end
        end
      end

      private def scan_metadata_expr(node : Crystal::ASTNode) : Nil
        case node
        when Crystal::Expressions
          node.expressions.each { |e| scan_metadata_expr(e) }
        when Crystal::Call
          inspect_metadata_call(node)
          if obj = node.obj
            scan_metadata_expr(obj)
          end
          node.args.each { |a| scan_metadata_expr(a) }
          if blk = node.block
            scan_metadata_expr(blk.body)
          end
        when Crystal::Assign
          scan_metadata_expr(node.value)
        when Crystal::OpAssign
          scan_metadata_expr(node.value)
        when Crystal::MultiAssign
          node.values.each { |v| scan_metadata_expr(v) }
        when Crystal::If
          scan_metadata_expr(node.cond)
          scan_metadata_expr(node.then)
          scan_metadata_expr(node.else)
        when Crystal::Unless
          scan_metadata_expr(node.cond)
          scan_metadata_expr(node.then)
          scan_metadata_expr(node.else)
        when Crystal::While
          scan_metadata_expr(node.cond)
          scan_metadata_expr(node.body)
        when Crystal::Until
          scan_metadata_expr(node.cond)
          scan_metadata_expr(node.body)
        when Crystal::Case
          if cond = node.cond
            scan_metadata_expr(cond)
          end
          node.whens.each { |w| scan_metadata_expr(w.body) }
          if el = node.else
            scan_metadata_expr(el)
          end
        when Crystal::ExceptionHandler
          scan_metadata_expr(node.body)
          if ens = node.ensure
            scan_metadata_expr(ens)
          end
        when Crystal::ArrayLiteral
          node.elements.each { |e| scan_metadata_expr(e) }
        when Crystal::TupleLiteral
          node.elements.each { |e| scan_metadata_expr(e) }
        when Crystal::HashLiteral
          node.entries.each do |ent|
            scan_metadata_expr(ent.key)
            scan_metadata_expr(ent.value)
          end
        when Crystal::NamedTupleLiteral
          node.entries.each { |ent| scan_metadata_expr(ent.value) }
        end
      end

      private def extract_property_arg(
        td : TypeDoc,
        access : String,
        arg : Crystal::ASTNode,
        mdoc : String,
        loc : Crystal::Location?,
      ) : Nil
        case arg
        when Crystal::TypeDeclaration
          pname = arg.var.to_s.lstrip('@')
          tname = arg.declared_type.to_s
          dval = arg.value.try { |v| compact_expr_str(v) } || ""
          td.properties << PropertyDoc.new(pname, access, tname, dval, mdoc, @rel_file, loc_line(arg.location || loc))
        when Crystal::Assign
          pname = arg.target.to_s.lstrip('@')
          dval = compact_expr_str(arg.value)
          td.properties << PropertyDoc.new(pname, access, "", dval, mdoc, @rel_file, loc_line(arg.location || loc))
        when Crystal::Call
          td.properties << PropertyDoc.new(arg.name, access, "", "", mdoc, @rel_file, loc_line(arg.location || loc))
        when Crystal::Var
          td.properties << PropertyDoc.new(arg.name, access, "", "", mdoc, @rel_file, loc_line(arg.location || loc))
        when Crystal::SymbolLiteral
          td.properties << PropertyDoc.new(arg.value, access, "", "", mdoc, @rel_file, loc_line(arg.location || loc))
        end
      end

      private def clean_doc(raw : String?) : String
        return "" unless raw
        raw.strip
      end

      private def nodoc?(doc : String) : Bool
        doc.starts_with?(":nodoc:")
      end

      private def loc_line(loc : Crystal::Location?) : Int32
        loc.try(&.line_number) || 1
      end

      private def compact_expr_str(node : Crystal::ASTNode) : String
        s = node.to_s.strip
        if s.includes?('\n')
          first = s.lines.first.strip
          "#{first} ..."
        elsif s.size > 72
          "#{s[0, 69]}..."
        else
          s
        end
      end
    end

    # Extracts complete documentation for a directory on disk or MEMFS (`project_dir`).
    def self.extract_project(
      project_dir : String,
      project_name : String = "Game Project",
      entry_rel : String = "main.cr",
      require_mapper : Proc(String, String)? = nil,
    ) : ProjectDocsBundle
      cr_files = [] of String
      md_files = [] of String

      walk_dir(project_dir, "") do |rel|
        next if rel.starts_with?(".citrine/") || rel.starts_with?(".git/") || rel.starts_with?("lib/")
        low = rel.downcase
        if low.ends_with?(".cr")
          cr_files << rel
        elsif low.ends_with?(".md") || low == "credits.txt"
          md_files << rel
        end
      end
      cr_files.sort!
      md_files.sort!

      # Ensure entry file is processed first so its banner & primary definitions come first
      if idx = cr_files.index(entry_rel)
        cr_files.delete_at(idx)
        cr_files.unshift(entry_rel)
      end

      shared_types = Hash(String, TypeDoc).new
      shared_meta = GameMetadataSummary.new
      warnings = [] of ParseWarningDoc
      overview_md = ""

      cr_files.each do |rel|
        full_p = File.join(project_dir, rel)
        next unless File.file?(full_p)
        source = File.read(full_p)

        shared_meta.source_files_count += 1
        shared_meta.total_lines_of_code += source.count('\n') + (source.empty? ? 0 : 1)
        if rel.starts_with?("tools/")
          shared_meta.macro_tools << rel unless shared_meta.macro_tools.includes?(rel)
        end

        if rel == entry_rel
          overview_md = extract_leading_file_banner(source)
        elsif overview_md.empty?
          cand = extract_leading_file_banner(source)
          overview_md = cand unless cand.empty?
        end

        req_hint = require_mapper ? require_mapper.call(rel) : ""

        begin
          parser = Crystal::Parser.new(source)
          parser.filename = rel
          parser.wants_doc = true
          ast = parser.parse

          extractor = AstExtractor.new(rel, req_hint)
          extractor.ingest_existing!(shared_types, shared_meta)
          extractor.process(ast)
        rescue ex : Crystal::SyntaxException
          warnings << ParseWarningDoc.new(
            file: rel,
            line: ex.line_number,
            column: ex.column_number,
            message: ex.message || "Crystal syntax error"
          )
        rescue ex : Exception
          warnings << ParseWarningDoc.new(
            file: rel,
            line: 1,
            column: 1,
            message: ex.message || "Parse error"
          )
        end
      end

      pages = [] of MarkdownPageDoc
      md_files.each do |rel|
        full_p = File.join(project_dir, rel)
        next unless File.file?(full_p)
        content = File.read(full_p)
        title = extract_markdown_title(content) || File.basename(rel)
        cat = rel.downcase == "readme.md" ? "Project README" : (rel.downcase == "credits.txt" ? "Asset Credits" : "Project Docs")
        pages << MarkdownPageDoc.new(
          id: "md_#{rel.gsub(/[^a-zA-Z0-9_]+/, "_")}",
          title: title,
          file: rel,
          category: cat,
          content: content
        )
      end

      # Filter out empty `TopLevel (...)` entries that have no defs, macros, or constants
      sorted_types = shared_types.values.reject do |td|
        td.kind == "script" &&
          td.constants.empty? &&
          td.properties.empty? &&
          td.constructors.empty? &&
          td.class_methods.empty? &&
          td.instance_methods.empty? &&
          td.macros.empty?
      end
      sorted_types.sort_by! { |td| {td.kind == "script" ? 1 : 0, td.full_name} }

      ProjectDocsBundle.new(
        project_name: project_name,
        overview_markdown: overview_md,
        game_meta: shared_meta,
        pages: pages,
        types: sorted_types,
        warnings: warnings
      )
    end

    def self.extract_project_json(
      project_dir : String,
      project_name : String = "Game Project",
      entry_rel : String = "main.cr",
    ) : String
      extract_project(project_dir, project_name, entry_rel).to_json
    rescue ex : Exception
      JSON.build do |j|
        j.object do
          j.field "ok", false
          j.field "error", "#{ex.class.name}: #{ex.message}"
        end
      end
    end

    private def self.extract_markdown_title(md : String) : String?
      md.each_line do |raw|
        s = raw.strip
        if s.starts_with?("# ")
          return s[2..].strip
        end
      end
      nil
    end

    private def self.walk_dir(base_dir : String, rel_prefix : String, &block : String -> Nil) : Nil
      return unless Dir.exists?(base_dir)
      Dir.children(base_dir).sort!.each do |entry|
        next if entry == "." || entry == ".."
        full = File.join(base_dir, entry)
        rel = rel_prefix.empty? ? entry : "#{rel_prefix}/#{entry}"
        if File.directory?(full)
          walk_dir(full, rel, &block)
        elsif File.file?(full)
          yield rel
        end
      end
    end
  end
end
