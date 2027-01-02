require "compiler/crystal/syntax"
require "json"
require "../parser/error"
require "./tool_runner"
require "../importers/fluorite_media"
require "../importers/mesh_importer"
require "../importers/font_importer"
require "../tools/model_importer"
require "../iso/disc_manifest"
require "../iso/pak_builder"

module Citrine
  class AnnotationInfo
    getter name : String
    getter short_name : String
    getter args : Array(Crystal::ASTNode)
    getter named_args : Hash(String, Crystal::ASTNode)
    getter named_entries : Array(Tuple(String, Crystal::ASTNode))
    getter raw_node : Crystal::Annotation

    def initialize(
      @name : String,
      @args : Array(Crystal::ASTNode),
      @named_args : Hash(String, Crystal::ASTNode),
      @named_entries : Array(Tuple(String, Crystal::ASTNode)),
      @raw_node : Crystal::Annotation,
    )
      @short_name = @name.split("::").last
    end

    def self.from_ast(ann : Crystal::Annotation) : AnnotationInfo
      full = ann.path.names.join("::")
      nmap = {} of String => Crystal::ASTNode
      nentries = [] of Tuple(String, Crystal::ASTNode)
      ann.named_args.try(&.each do |na|
        nmap[na.name] = na.value
        nentries << {na.name, na.value}
      end)
      AnnotationInfo.new(full, ann.args.dup, nmap, nentries, ann)
    end

    def matches?(query : String) : Bool
      clean = query.strip.gsub(/^::/, "")
      return false if clean.empty?
      @name == clean || @short_name == clean || @name.ends_with?("::#{clean}")
    end
  end

  class ArgInfo
    getter name : String
    getter internal_name : String
    getter restriction : String
    getter restriction_node : Crystal::ASTNode?
    getter default_value : Crystal::ASTNode?

    def initialize(
      @name : String,
      @internal_name : String,
      @restriction : String = "",
      @restriction_node : Crystal::ASTNode? = nil,
      @default_value : Crystal::ASTNode? = nil,
    )
    end

    def has_default_value? : Bool
      !@default_value.nil?
    end
  end

  class VarInfo
    getter name : String
    property type_name : String
    property default_value : Crystal::ASTNode?
    getter annotations : Array(AnnotationInfo)

    def initialize(
      @name : String,
      @type_name : String,
      @default_value : Crystal::ASTNode? = nil,
      @annotations : Array(AnnotationInfo) = [] of AnnotationInfo,
    )
    end

    def has_default_value? : Bool
      !@default_value.nil?
    end

    def annotation(query : String) : AnnotationInfo?
      idx = @annotations.size - 1
      while idx >= 0
        return @annotations[idx] if @annotations[idx].matches?(query)
        idx -= 1
      end
      nil
    end

    def annotations_for(query : String) : Array(AnnotationInfo)
      @annotations.select(&.matches?(query))
    end
  end

  class MethodInfo
    getter name : String
    getter args : Array(ArgInfo)
    getter return_type : String
    getter return_type_node : Crystal::ASTNode?
    getter visibility : String
    getter accepts_block : Bool
    getter body : Crystal::ASTNode?
    getter annotations : Array(AnnotationInfo)

    def initialize(
      @name : String,
      @args : Array(ArgInfo) = [] of ArgInfo,
      @return_type : String = "",
      @return_type_node : Crystal::ASTNode? = nil,
      @visibility : String = "public",
      @accepts_block : Bool = false,
      @body : Crystal::ASTNode? = nil,
      @annotations : Array(AnnotationInfo) = [] of AnnotationInfo,
    )
    end

    def annotation(query : String) : AnnotationInfo?
      idx = @annotations.size - 1
      while idx >= 0
        return @annotations[idx] if @annotations[idx].matches?(query)
        idx -= 1
      end
      nil
    end

    def annotations_for(query : String) : Array(AnnotationInfo)
      @annotations.select(&.matches?(query))
    end
  end

  class TypeInfo
    getter name : String
    property is_struct : Bool
    property superclass_name : String?
    getter instance_vars : Array(VarInfo)
    getter methods : Array(MethodInfo)
    getter constants : Array(String)
    getter annotations : Array(AnnotationInfo)
    getter finished_hooks : Array(Crystal::Macro)

    def initialize(
      @name : String,
      @is_struct : Bool = false,
      @superclass_name : String? = nil,
      @annotations : Array(AnnotationInfo) = [] of AnnotationInfo,
    )
      @instance_vars = [] of VarInfo
      @methods = [] of MethodInfo
      @constants = [] of String
      @finished_hooks = [] of Crystal::Macro
    end

    def annotation(query : String) : AnnotationInfo?
      idx = @annotations.size - 1
      while idx >= 0
        return @annotations[idx] if @annotations[idx].matches?(query)
        idx -= 1
      end
      nil
    end

    def annotations_for(query : String) : Array(AnnotationInfo)
      @annotations.select(&.matches?(query))
    end
  end

  # Structured compile-time value representation for Crystal macro evaluation (`{{ ... }}` & `{% ... %}`).
  class MacroValue
    enum Kind
      NilVal
      BoolVal
      IntVal
      StringVal
      SymbolVal
      IdVal
      ArrayVal
      HashVal
      NamedArgVal
      AstVal
      TypeVal
      VarMetaVal
      MethodMetaVal
      ArgMetaVal
      AnnotationVal
    end

    getter kind : Kind
    getter bool_val : Bool = false
    getter int_val : Int64 = 0_i64
    getter str_val : String = ""
    getter raw_lit : String = ""
    getter array_items : Array(MacroValue) = [] of MacroValue
    getter hash_entries : Array(Tuple(String, MacroValue)) = [] of Tuple(String, MacroValue)
    getter ast_node : Crystal::ASTNode? = nil
    getter type_info : TypeInfo? = nil
    getter var_info : VarInfo? = nil
    getter method_info : MethodInfo? = nil
    getter arg_info : ArgInfo? = nil
    getter ann_info : AnnotationInfo? = nil

    def initialize(@kind : Kind)
    end

    def self.nil_val : MacroValue
      MacroValue.new(Kind::NilVal)
    end

    def self.bool_val(v : Bool) : MacroValue
      mv = MacroValue.new(Kind::BoolVal)
      mv.set_bool!(v)
      mv
    end

    def self.int_val(v : Int64, raw : String = "") : MacroValue
      mv = MacroValue.new(Kind::IntVal)
      mv.set_int!(v, raw.empty? ? v.to_s : raw)
      mv
    end

    def self.string_val(v : String, ast : Crystal::ASTNode? = nil) : MacroValue
      mv = MacroValue.new(Kind::StringVal)
      mv.set_str!(v, ast)
      mv
    end

    def self.symbol_val(v : String, ast : Crystal::ASTNode? = nil) : MacroValue
      mv = MacroValue.new(Kind::SymbolVal)
      mv.set_str!(v, ast)
      mv
    end

    def self.id_val(v : String, ast : Crystal::ASTNode? = nil) : MacroValue
      mv = MacroValue.new(Kind::IdVal)
      mv.set_str!(v, ast)
      mv
    end

    def self.array_val(items : Array(MacroValue)) : MacroValue
      mv = MacroValue.new(Kind::ArrayVal)
      mv.set_array!(items)
      mv
    end

    def self.hash_val(entries : Array(Tuple(String, MacroValue))) : MacroValue
      mv = MacroValue.new(Kind::HashVal)
      mv.set_hash!(entries)
      mv
    end

    def self.named_arg_val(name : String, val : MacroValue) : MacroValue
      mv = MacroValue.new(Kind::NamedArgVal)
      mv.set_named_arg!(name, val)
      mv
    end

    def self.ast_val(node : Crystal::ASTNode) : MacroValue
      mv = MacroValue.new(Kind::AstVal)
      mv.set_ast!(node)
      mv
    end

    def self.type_val(ti : TypeInfo) : MacroValue
      mv = MacroValue.new(Kind::TypeVal)
      mv.set_type!(ti)
      mv
    end

    def self.var_meta_val(vi : VarInfo) : MacroValue
      mv = MacroValue.new(Kind::VarMetaVal)
      mv.set_var_meta!(vi)
      mv
    end

    def self.method_meta_val(mi : MethodInfo) : MacroValue
      mv = MacroValue.new(Kind::MethodMetaVal)
      mv.set_method_meta!(mi)
      mv
    end

    def self.arg_meta_val(ai : ArgInfo) : MacroValue
      mv = MacroValue.new(Kind::ArgMetaVal)
      mv.set_arg_meta!(ai)
      mv
    end

    def self.annotation_val(ani : AnnotationInfo) : MacroValue
      mv = MacroValue.new(Kind::AnnotationVal)
      mv.set_ann!(ani)
      mv
    end

    protected def set_bool!(v : Bool)
      @bool_val = v
    end

    protected def set_int!(v : Int64, raw : String)
      @int_val = v
      @raw_lit = raw
    end

    protected def set_str!(v : String, ast : Crystal::ASTNode? = nil)
      @str_val = v
      @ast_node = ast
    end

    protected def set_array!(items : Array(MacroValue))
      @array_items = items
    end

    protected def set_hash!(entries : Array(Tuple(String, MacroValue)))
      @hash_entries = entries
    end

    protected def set_named_arg!(name : String, val : MacroValue)
      @str_val = name
      @array_items = [val]
    end

    protected def set_ast!(node : Crystal::ASTNode)
      @ast_node = node
    end

    protected def set_type!(ti : TypeInfo)
      @type_info = ti
    end

    protected def set_var_meta!(vi : VarInfo)
      @var_info = vi
    end

    protected def set_method_meta!(mi : MethodInfo)
      @method_info = mi
    end

    protected def set_arg_meta!(ai : ArgInfo)
      @arg_info = ai
    end

    protected def set_ann!(ani : AnnotationInfo)
      @ann_info = ani
    end

    def self.from_ast(node : Crystal::ASTNode?) : MacroValue
      return nil_val if node.nil? || node.is_a?(Crystal::NilLiteral) || node.is_a?(Crystal::Nop)
      case node
      when Crystal::BoolLiteral
        bool_val(node.value)
      when Crystal::StringLiteral
        string_val(node.value, node)
      when Crystal::CharLiteral
        string_val(node.value.to_s, node)
      when Crystal::SymbolLiteral
        symbol_val(node.value, node)
      when Crystal::NumberLiteral
        if iv = parse_int_literal(node.value)
          if !node.value.includes?(".") && !node.kind.f32? && !node.kind.f64?
            return int_val(iv, node.to_s)
          end
        end
        ast_val(node)
      when Crystal::ArrayLiteral
        array_val(node.elements.map { |e| from_ast(e).as(MacroValue) })
      when Crystal::TupleLiteral
        array_val(node.elements.map { |e| from_ast(e).as(MacroValue) })
      when Crystal::NamedTupleLiteral
        hash_val(node.entries.map { |en| {en.key, from_ast(en.value)} })
      else
        ast_val(node)
      end
    end

    def self.parse_int_literal(raw : String) : Int64?
      s = raw.strip
      s = s.sub(/_?(i8|i16|i32|i64|u8|u16|u32|u64)\z/, "")
      clean = s.gsub("_", "")
      return nil if clean.empty? || clean.includes?(".")
      neg = false
      if clean.starts_with?("-")
        neg = true
        clean = clean[1..]
      elsif clean.starts_with?("+")
        clean = clean[1..]
      end
      val : Int64? = if clean.starts_with?("0x") || clean.starts_with?("0X")
        clean[2..].to_i64?(16)
      elsif clean.starts_with?("0b") || clean.starts_with?("0B")
        clean[2..].to_i64?(2)
      elsif clean.starts_with?("0o") || clean.starts_with?("0O")
        clean[2..].to_i64?(8)
      else
        clean.to_i64?
      end
      val ? (neg ? -val : val) : nil
    end

    def truthy? : Bool
      case @kind
      when Kind::NilVal  then false
      when Kind::BoolVal then @bool_val
      else                    true
      end
    end

    def to_i64?(constants : Hash(String, Crystal::ASTNode)? = nil) : Int64?
      case @kind
      when Kind::IntVal
        @int_val
      when Kind::StringVal, Kind::IdVal, Kind::SymbolVal
        if iv = MacroValue.parse_int_literal(@str_val)
          return iv
        end
        if constants && (cnode = (constants[@str_val]? || constants[@str_val.split("::").last]?))
          return MacroValue.from_ast(cnode).to_i64?(nil)
        end
        nil
      when Kind::AstVal
        if n = @ast_node
          if iv = MacroValue.parse_int_literal(n.to_s)
            return iv
          end
          if constants && n.is_a?(Crystal::Path)
            full = n.names.join("::")
            if cnode = (constants[full]? || constants[n.names.last]?)
              return MacroValue.from_ast(cnode).to_i64?(nil)
            end
          end
        end
        nil
      else
        nil
      end
    end

    # Raw unquoted string representation (for string interpolation, `.id`, comparisons, and tool args).
    def to_raw_s : String
      case @kind
      when Kind::NilVal        then ""
      when Kind::BoolVal       then @bool_val.to_s
      when Kind::IntVal        then @int_val.to_s
      when Kind::StringVal     then @str_val
      when Kind::SymbolVal     then @str_val
      when Kind::IdVal         then @str_val
      when Kind::NamedArgVal   then "#{@str_val}: #{@array_items[0].to_code_s}"
      when Kind::ArrayVal      then "[" + @array_items.map(&.to_code_s).join(", ") + "]"
      when Kind::HashVal       then "{" + @hash_entries.map { |(k, v)| "#{k}: #{v.to_code_s}" }.join(", ") + "}"
      when Kind::AstVal        then @ast_node.try(&.to_s) || ""
      when Kind::TypeVal       then @type_info.try(&.name) || ""
      when Kind::VarMetaVal    then @var_info.try(&.name) || ""
      when Kind::MethodMetaVal then @method_info.try(&.name) || ""
      when Kind::ArgMetaVal    then @arg_info.try(&.name) || ""
      when Kind::AnnotationVal then @ann_info.try(&.raw_node.to_s) || ""
      else                          ""
      end
    end

    # Crystal source code representation emitted by `{{ expr }}`.
    def to_code_s : String
      case @kind
      when Kind::NilVal
        "nil"
      when Kind::BoolVal
        @bool_val ? "true" : "false"
      when Kind::IntVal
        @raw_lit.empty? ? @int_val.to_s : @raw_lit
      when Kind::StringVal
        @str_val.inspect
      when Kind::SymbolVal
        @str_val =~ /\A[A-Za-z_]\w*[?!]?\z/ ? ":#{@str_val}" : ":#{@str_val.inspect}"
      when Kind::IdVal
        @str_val
      when Kind::NamedArgVal
        "#{@str_val}: #{@array_items[0].to_code_s}"
      when Kind::ArrayVal
        "[" + @array_items.map(&.to_code_s).join(", ") + "]"
      when Kind::HashVal
        "{" + @hash_entries.map { |(k, v)| "#{k.inspect} => #{v.to_code_s}" }.join(", ") + "}"
      when Kind::AstVal
        @ast_node.try(&.to_s) || "nil"
      when Kind::TypeVal
        @type_info.try(&.name) || ""
      when Kind::VarMetaVal
        @var_info.try(&.name) || ""
      when Kind::MethodMetaVal
        @method_info.try(&.name) || ""
      when Kind::ArgMetaVal
        @arg_info.try(&.name) || ""
      when Kind::AnnotationVal
        @ann_info.try(&.raw_node.to_s) || "nil"
      else
        "nil"
      end
    end

    # String produced by `.stringify` (returned wrapped in a `StringVal` by the evaluator).
    def to_stringify_s : String
      case @kind
      when Kind::StringVal
        @ast_node ? @str_val.inspect : @str_val
      when Kind::SymbolVal
        ":#{@str_val}"
      when Kind::IntVal
        @raw_lit.empty? ? @int_val.to_s : @raw_lit
      when Kind::IdVal
        @str_val
      else
        to_code_s
      end
    end

    def macro_class_name : String
      case @kind
      when Kind::NilVal        then "NilLiteral"
      when Kind::BoolVal       then "BoolLiteral"
      when Kind::IntVal        then "NumberLiteral"
      when Kind::StringVal     then "StringLiteral"
      when Kind::SymbolVal     then "SymbolLiteral"
      when Kind::IdVal         then "MacroId"
      when Kind::ArrayVal      then "ArrayLiteral"
      when Kind::HashVal       then "HashLiteral"
      when Kind::NamedArgVal   then "NamedArgument"
      when Kind::TypeVal       then "TypeNode"
      when Kind::VarMetaVal    then "MetaVar"
      when Kind::MethodMetaVal then "Def"
      when Kind::ArgMetaVal    then "Arg"
      when Kind::AnnotationVal then "Annotation"
      when Kind::AstVal
        if n = @ast_node
          n.class.name.split("::").last
        else
          "NilLiteral"
        end
      else
        "ASTNode"
      end
    end

    def matches_macro_isa?(type_query : String) : Bool
      clean = type_query.strip.gsub(/^::/, "").gsub(/^Crystal::/, "")
      return true if clean == "ASTNode"
      cname = macro_class_name
      return true if cname == clean
      case clean
      when "Nil"
        @kind == Kind::NilVal
      when "Bool"
        @kind == Kind::BoolVal
      when "NumberLiteral"
        @kind == Kind::IntVal || (@kind == Kind::AstVal && @ast_node.is_a?(Crystal::NumberLiteral))
      when "StringLiteral"
        @kind == Kind::StringVal
      when "SymbolLiteral"
        @kind == Kind::SymbolVal
      when "ArrayLiteral", "TupleLiteral"
        @kind == Kind::ArrayVal || (@kind == Kind::AstVal && (@ast_node.is_a?(Crystal::ArrayLiteral) || @ast_node.is_a?(Crystal::TupleLiteral)))
      when "Expressions"
        if @kind == Kind::AstVal && (n = @ast_node)
          unwrap_parens(n).is_a?(Crystal::Expressions)
        else
          false
        end
      else
        if @kind == Kind::AstVal && (n = @ast_node)
          unwrap_parens(n).class.name.split("::").last == clean
        else
          false
        end
      end
    end

    def unwrap_parens(node : Crystal::ASTNode) : Crystal::ASTNode
      cur = node
      while cur.is_a?(Crystal::Expressions) && cur.expressions.size == 1 && cur.keyword.paren?
        cur = cur.expressions[0]
      end
      cur
    end

    def equals_value?(other : MacroValue, constants : Hash(String, Crystal::ASTNode)? = nil) : Bool
      if @kind == Kind::NilVal || other.kind == Kind::NilVal
        return @kind == Kind::NilVal && other.kind == Kind::NilVal
      end
      if @kind == Kind::BoolVal || other.kind == Kind::BoolVal
        return @kind == Kind::BoolVal && other.kind == Kind::BoolVal && @bool_val == other.bool_val
      end
      if @kind == Kind::SymbolVal && other.kind == Kind::SymbolVal
        return @str_val == other.str_val
      end
      if (@kind == Kind::IntVal || other.kind == Kind::IntVal)
        if (li = to_i64?(constants)) && (ri = other.to_i64?(constants))
          return li == ri
        end
      end
      if text_like? && other.text_like?
        if @kind == Kind::SymbolVal || other.kind == Kind::SymbolVal
          # Symbol only equals Symbol (unless compared via .id / .stringify)
          return @kind == other.kind && @str_val == other.str_val
        end
        return to_raw_s == other.to_raw_s
      end
      to_code_s == other.to_code_s
    end

    def text_like? : Bool
      @kind == Kind::StringVal || @kind == Kind::IdVal || @kind == Kind::SymbolVal ||
        @kind == Kind::TypeVal || @kind == Kind::VarMetaVal || @kind == Kind::MethodMetaVal || @kind == Kind::ArgMetaVal
    end
  end

  class MacroScope
    getter vars : Hash(String, MacroValue)

    def initialize(parent : MacroScope? = nil)
      @vars = parent ? parent.vars.dup : ({} of String => MacroValue)
    end

    def []?(key : String) : MacroValue?
      @vars[key]?
    end

    def []=(key : String, val : MacroValue) : MacroValue
      @vars[key] = val
    end

    def has_key?(key : String) : Bool
      @vars.has_key?(key)
    end
  end

  class MacroExpander
    getter macros : Hash(String, Crystal::Macro)
    getter macro_origins : Hash(String, String)
    getter scanned_macro_files : Set(String)
    getter inherited_hooks : Hash(String, Crystal::Macro)
    getter included_hooks : Hash(String, Crystal::Macro)
    getter extended_hooks : Hash(String, Crystal::Macro)
    getter top_finished_hooks : Array(Crystal::Macro)
    getter constant_arrays : Hash(String, Crystal::ArrayLiteral)
    getter constant_literals : Hash(String, Crystal::ASTNode)
    property current_type : TypeInfo? = nil
    property current_module_name : String? = nil
    property filename : String? = nil
    property project_dir : String
    property release_mode : Bool = false
    @active_macro_origin : String? = nil
    @known_vars : Set(String) = Set(String).new
    @@hygiene_counter : Int32 = 0

    def initialize(
      @filename : String? = nil,
      project_dir : String? = nil,
      macros : Hash(String, Crystal::Macro)? = nil,
      macro_origins : Hash(String, String)? = nil,
      scanned_macro_files : Set(String)? = nil,
      @release_mode : Bool = false,
    )
      @project_dir = project_dir || (@filename ? File.dirname(File.expand_path(@filename.not_nil!)) : Dir.current)
      @macros = macros || ({} of String => Crystal::Macro)
      @macro_origins = macro_origins || ({} of String => String)
      @scanned_macro_files = scanned_macro_files || Set(String).new
      @inherited_hooks = {} of String => Crystal::Macro
      @included_hooks = {} of String => Crystal::Macro
      @extended_hooks = {} of String => Crystal::Macro
      @top_finished_hooks = [] of Crystal::Macro
      @constant_arrays = {} of String => Crystal::ArrayLiteral
      @constant_literals = {} of String => Crystal::ASTNode
      if fn = @filename
        canon = File.expand_path(fn)
        @scanned_macro_files << canon
      end
    end

    private def make_default_scope : MacroScope
      sc = MacroScope.new
      if ct = @current_type
        sc["@type"] = MacroValue.type_val(ct)
      end
      sc
    end

    private def parse_macro_generated_code(code_str : String, origin_name : String, call_node : Crystal::ASTNode? = nil) : Crystal::ASTNode
      return Crystal::Nop.new if code_str.strip.empty?
      begin
        if @known_vars.empty?
          Crystal::Parser.new(code_str).parse
        else
          Crystal::Parser.new(code_str, var_scopes: [@known_vars.dup]).parse
        end
      rescue ex : Crystal::SyntaxException
        loc = call_node.try(&.location)
        raise ParseError.new(
          "Syntax error in expanded macro '#{origin_name}': #{ex.message}\nExpanded source:\n#{code_str}",
          filename: @filename,
          line_number: loc.try(&.line_number) || ex.line_number,
          column_number: loc.try(&.column_number) || ex.column_number
        )
      end
    end

    def expand(node : Crystal::ASTNode) : Crystal::ASTNode
      expand_node(node, is_top_level: true)
    end

    private def expand_node(node : Crystal::ASTNode, is_top_level : Bool = false) : Crystal::ASTNode
      case node
      when Crystal::Expressions
        expanded_exprs = [] of Crystal::ASTNode
        pending_anns = [] of AnnotationInfo
        shared_scope = make_default_scope

        node.expressions.each do |child|
          if child.is_a?(Crystal::Annotation)
            pending_anns << AnnotationInfo.from_ast(child)
            expanded_exprs << child
            next
          end

          attached_anns = pending_anns.empty? ? nil : pending_anns.dup
          pending_anns.clear unless child.is_a?(Crystal::Nop)

          if child.is_a?(Crystal::Macro)
            expanded_exprs << register_macro_node(child)
          elsif child.is_a?(Crystal::ClassDef)
            exp_cls = expand_class_def(child, attached_anns)
            expanded_exprs << exp_cls
          elsif child.is_a?(Crystal::Require)
            preload_macros_from_require(child.string)
            expanded_exprs << child
          elsif child.is_a?(Crystal::MacroExpression)
            exp_node = expand_macro_expression_in_scope(child, shared_scope)
            if exp_node.is_a?(Crystal::Expressions)
              exp_node.expressions.each { |e| expanded_exprs << expand_node(e) }
            elsif !exp_node.is_a?(Crystal::Nop)
              expanded_exprs << expand_node(exp_node)
            end
          elsif child.is_a?(Crystal::Include)
            expanded_exprs << child
            run_included_hook_for(child.name.to_s.gsub(/^::/, ""), child, expanded_exprs)
          elsif child.is_a?(Crystal::Extend)
            expanded_exprs << child
            run_extended_hook_for(child.name.to_s.gsub(/^::/, ""), child, expanded_exprs)
          elsif child.is_a?(Crystal::Call) && child.obj.nil? && child.name == "include" && child.args.size == 1
            expanded_exprs << child
            run_included_hook_for(child.args[0].to_s.gsub(/^::/, ""), child, expanded_exprs)
          elsif child.is_a?(Crystal::Call) && child.obj.nil? && child.name == "extend" && child.args.size == 1
            expanded_exprs << child
            run_extended_hook_for(child.args[0].to_s.gsub(/^::/, ""), child, expanded_exprs)
          elsif child.is_a?(Crystal::Call) && is_macro_call?(child)
            expanded = expand_call(child)
            if expanded.same?(child)
              expanded_exprs << expand_call_children(child)
            elsif expanded.is_a?(Crystal::Expressions)
              expanded.expressions.each do |e|
                ee = expand_node(e)
                register_generated_member_on_current_type(ee)
                expanded_exprs << ee
              end
            else
              ee = expand_node(expanded)
              register_generated_member_on_current_type(ee)
              expanded_exprs << ee
            end
          elsif child.is_a?(Crystal::MacroFor)
            expanded = expand_macro_for(child, shared_scope)
            if expanded.is_a?(Crystal::Expressions)
              expanded.expressions.each do |e|
                ee = expand_node(e)
                register_generated_member_on_current_type(ee)
                expanded_exprs << ee
              end
            else
              ee = expand_node(expanded)
              register_generated_member_on_current_type(ee)
              expanded_exprs << ee
            end
          elsif child.is_a?(Crystal::MacroIf)
            expanded = expand_macro_if(child, shared_scope)
            if expanded.is_a?(Crystal::Expressions)
              expanded.expressions.each do |e|
                ee = expand_node(e)
                register_generated_member_on_current_type(ee)
                expanded_exprs << ee
              end
            else
              ee = expand_node(expanded)
              register_generated_member_on_current_type(ee)
              expanded_exprs << ee
            end
          else
            expanded_exprs << expand_node(child)
          end
        end

        if is_top_level && !@top_finished_hooks.empty?
          hooks = @top_finished_hooks.dup
          @top_finished_hooks.clear
          hooks.each do |fh|
            f_scope = make_default_scope
            f_src = String.build { |io| dump_macro_body(fh.body, f_scope, io) }
            f_ast = expand_node(parse_macro_generated_code(f_src, "finished", fh))
            if f_ast.is_a?(Crystal::Expressions)
              f_ast.expressions.each { |fe| expanded_exprs << fe }
            else
              expanded_exprs << f_ast
            end
          end
        end

        Crystal::Expressions.new(expanded_exprs)
      when Crystal::Macro
        register_macro_node(node)
      when Crystal::ClassDef
        expand_class_def(node, nil)
      when Crystal::ModuleDef
        mod_name = node.name.to_s
        old_mod = @current_module_name
        @current_module_name = mod_name
        if body = node.body
          norm_body = body.is_a?(Crystal::Expressions) ? body : Crystal::Expressions.new([body])
          node.body = expand_node(norm_body)
        end
        @current_module_name = old_mod
        node
      when Crystal::Def
        saved_vars = @known_vars.dup
        node.args.each { |a| @known_vars << a.name.gsub(/^@/, "") unless a.name.empty? }
        if body = node.body
          node.body = expand_node(body)
        end
        @known_vars = saved_vars
        node
      when Crystal::FunDef
        if body = node.body
          saved_vars = @known_vars.dup
          node.args.each { |a| @known_vars << a.name unless a.name.empty? }
          node.body = expand_node(body)
          @known_vars = saved_vars
        end
        node
      when Crystal::VisibilityModifier
        node.exp = expand_node(node.exp)
        node
      when Crystal::MacroFor
        expand_node(expand_macro_for(node, make_default_scope))
      when Crystal::MacroIf
        expand_node(expand_macro_if(node, make_default_scope))
      when Crystal::MacroExpression
        expand_node(expand_macro_expression_in_scope(node, make_default_scope))
      when Crystal::MacroVerbatim
        raw_src = String.build { |io| dump_verbatim_body(node.exp, io) }
        return Crystal::Nop.new if raw_src.strip.empty?
        expand_node(parse_macro_generated_code(raw_src, "verbatim", node))
      when Crystal::Assign
        if (t_var = node.target).is_a?(Crystal::Var)
          @known_vars << t_var.name
        end
        node.target = expand_node(node.target)
        node.value = expand_node(node.value)
        if (t_var2 = node.target).is_a?(Crystal::Var)
          @known_vars << t_var2.name
        end
        t_str = node.target.to_s
        if t_str =~ /^[A-Z]/
          @constant_literals[t_str] = node.value
          @constant_literals[t_str.split("::").last] = node.value
          if node.value.is_a?(Crystal::ArrayLiteral)
            @constant_arrays[t_str] = node.value.as(Crystal::ArrayLiteral)
            @constant_arrays[t_str.split("::").last] = node.value.as(Crystal::ArrayLiteral)
          end
        end
        node
      when Crystal::TypeDeclaration
        if (td_var = node.var).is_a?(Crystal::Var)
          @known_vars << td_var.name
        end
        if td_val = node.value
          node.value = expand_node(td_val)
        end
        node
      when Crystal::MultiAssign
        node.values = node.values.map { |v| expand_node(v).as(Crystal::ASTNode) }
        node.targets.each do |tgt|
          @known_vars << tgt.name if tgt.is_a?(Crystal::Var) && !tgt.name.empty?
        end
        node.targets = node.targets.map { |t| expand_node(t).as(Crystal::ASTNode) }
        node
      when Crystal::BinaryOp
        node.left = expand_node(node.left)
        node.right = expand_node(node.right)
        node
      when Crystal::If
        node.cond = expand_node(node.cond)
        node.then = expand_node(node.then)
        if node_else = node.else
          node.else = expand_node(node_else)
        end
        node
      when Crystal::Unless
        node.cond = expand_node(node.cond)
        node.then = expand_node(node.then)
        if node_else = node.else
          node.else = expand_node(node_else)
        end
        node
      when Crystal::While
        node.cond = expand_node(node.cond)
        node.body = expand_node(node.body)
        node
      when Crystal::Until
        node.cond = expand_node(node.cond)
        node.body = expand_node(node.body)
        node
      when Crystal::Case
        if c_cond = node.cond
          node.cond = expand_node(c_cond)
        end
        node.whens.each do |w|
          w.conds = w.conds.map { |wc| expand_node(wc).as(Crystal::ASTNode) }
          w.body = expand_node(w.body)
        end
        if c_else = node.else
          node.else = expand_node(c_else)
        end
        node
      when Crystal::ExceptionHandler
        node.body = expand_node(node.body)
        node.rescues.try(&.each do |r|
          saved_vars = @known_vars.dup
          if (rname = r.name) && !rname.empty?
            @known_vars << rname
          end
          r.body = expand_node(r.body)
          @known_vars = saved_vars
        end)
        if eh_else = node.else
          node.else = expand_node(eh_else)
        end
        if eh_ens = node.ensure
          node.ensure = expand_node(eh_ens)
        end
        node
      when Crystal::OpAssign
        node.target = expand_node(node.target)
        node.value = expand_node(node.value)
        node
      when Crystal::Return, Crystal::Break, Crystal::Next
        if r_exp = node.exp
          node.exp = expand_node(r_exp)
        end
        node
      when Crystal::ArrayLiteral
        node.elements = node.elements.map { |el| expand_node(el).as(Crystal::ASTNode) }
        node
      when Crystal::TupleLiteral
        node.elements = node.elements.map { |el| expand_node(el).as(Crystal::ASTNode) }
        node
      when Crystal::HashLiteral
        node.entries = node.entries.map do |en|
          Crystal::HashLiteral::Entry.new(expand_node(en.key), expand_node(en.value))
        end
        node
      when Crystal::NamedTupleLiteral
        node.entries = node.entries.map do |en|
          Crystal::NamedTupleLiteral::Entry.new(en.key, expand_node(en.value))
        end
        node
      when Crystal::StringInterpolation
        node.expressions = node.expressions.map { |ex| expand_node(ex).as(Crystal::ASTNode) }
        node
      when Crystal::ProcLiteral
        if p_body = node.def.body
          saved_vars = @known_vars.dup
          node.def.args.each { |a| @known_vars << a.name.gsub(/^@/, "") unless a.name.empty? }
          node.def.body = expand_node(p_body)
          @known_vars = saved_vars
        end
        node
      when Crystal::Call
        if is_macro_call?(node)
          expanded = expand_call(node)
          expanded.same?(node) ? expand_call_children(node) : expand_node(expanded)
        else
          expand_call_children(node)
        end
      else
        node
      end
    end

    private def register_macro_node(child : Crystal::Macro) : Crystal::ASTNode
      if child.name == "method_missing" && (@current_type || @current_module_name)
        return child
      elsif child.name == "inherited" && (ct = @current_type)
        @inherited_hooks[ct.name] = child
        @inherited_hooks[ct.name.split("::").last] = child
      elsif child.name == "included" && (cm = @current_module_name)
        @included_hooks[cm] = child
        @included_hooks[cm.split("::").last] = child
      elsif child.name == "extended" && (cm = @current_module_name)
        @extended_hooks[cm] = child
        @extended_hooks[cm.split("::").last] = child
      elsif child.name == "finished"
        if ct = @current_type
          ct.finished_hooks << child
        else
          @top_finished_hooks << child
        end
      else
        @macros[child.name] = child
        if fn = @filename
          @macro_origins[child.name] = File.expand_path(fn)
        end
      end
      Crystal::Nop.new
    end

    private def run_extended_hook_for(mod_n : String, site : Crystal::ASTNode, out_exprs : Array(Crystal::ASTNode)) : Nil
      if hook = (@extended_hooks[mod_n]? || @extended_hooks[mod_n.split("::").last]?)
        h_scope = make_default_scope
        if ct = @current_type
          h_scope["@type"] = MacroValue.type_val(ct)
        end
        hook_src = String.build { |io| dump_macro_body(hook.body, h_scope, io) }
        hook_ast = expand_node(parse_macro_generated_code(hook_src, "#{mod_n}::extended", site))
        if hook_ast.is_a?(Crystal::Expressions)
          hook_ast.expressions.each do |he|
            register_generated_member_on_current_type(he)
            out_exprs << he
          end
        else
          register_generated_member_on_current_type(hook_ast)
          out_exprs << hook_ast
        end
      end
      nil
    end

    private class HygienicVarRestorer < Crystal::Transformer
      def initialize(@var_names : Set(String))
      end

      def transform(node : Crystal::Call) : Crystal::ASTNode
        if node.obj.nil? && node.args.empty? && node.named_args.nil? && node.block.nil? && node.block_arg.nil? &&
           (@var_names.includes?(node.name) || node.name.starts_with?("__mm_arg_"))
          return Crystal::Var.new(node.name)
        end
        super
      end
    end

    def self.expand_method_missing_ast(
      macro_node : Crystal::Macro,
      call_node : Crystal::Call,
      filename : String? = nil,
      known_locals : Iterable(String)? = nil,
    ) : Crystal::ASTNode
      exp = MacroExpander.new(filename)
      local_set = Set(String).new
      known_locals.try(&.each { |ln| local_set << ln })
      call_node.args.each do |ca|
        if ca.is_a?(Crystal::Var)
          local_set << ca.name
        end
      end
      res = exp.expand_method_missing_call(macro_node, call_node)
      local_set.empty? ? res : res.transform(HygienicVarRestorer.new(local_set))
    end

    def expand_method_missing_call(
      macro_node : Crystal::Macro,
      call_node : Crystal::Call,
    ) : Crystal::ASTNode
      scope = make_default_scope
      param_name = macro_node.args.first?.try(&.name) || "call"
      clean_call = Crystal::Call.new(
        nil,
        call_node.name,
        call_node.args,
        block: call_node.block,
        block_arg: call_node.block_arg,
        named_args: call_node.named_args
      )
      scope[param_name] = MacroValue.from_ast(clean_call)
      src = String.build { |io| dump_macro_body(macro_node.body, scope, io) }
      parsed = parse_macro_generated_code(src, "method_missing(#{call_node.name})", call_node)
      expand(parsed)
    end

    private def run_included_hook_for(mod_n : String, site : Crystal::ASTNode, out_exprs : Array(Crystal::ASTNode)) : Nil
      if (hook = (@included_hooks[mod_n]? || @included_hooks[mod_n.split("::").last]?)) && (ct = @current_type)
        h_scope = make_default_scope
        h_scope["@type"] = MacroValue.type_val(ct)
        hook_src = String.build { |io| dump_macro_body(hook.body, h_scope, io) }
        hook_ast = expand_node(parse_macro_generated_code(hook_src, "#{mod_n}::included", site))
        if hook_ast.is_a?(Crystal::Expressions)
          hook_ast.expressions.each do |he|
            register_generated_member_on_current_type(he)
            out_exprs << he
          end
        else
          register_generated_member_on_current_type(hook_ast)
          out_exprs << hook_ast
        end
      end
      nil
    end

    private def expand_class_def(node : Crystal::ClassDef, attached_anns : Array(AnnotationInfo)?) : Crystal::ClassDef
      cls_name = node.name.to_s
      sc_str = node.superclass.try { |s| s.to_s.gsub(/^::/, "") }
      type_info = TypeInfo.new(
        cls_name,
        is_struct: node.struct?,
        superclass_name: sc_str,
        annotations: attached_anns || ([] of AnnotationInfo)
      )
      prescan_class_body(node.body, type_info)

      old_type = @current_type
      @current_type = type_info

      hook_prepend = [] of Crystal::ASTNode
      if sc_n = sc_str
        if hook = (@inherited_hooks[sc_n]? || @inherited_hooks[sc_n.split("::").last]?)
          h_scope = make_default_scope
          h_scope["@type"] = MacroValue.type_val(type_info)
          hook_src = String.build { |io| dump_macro_body(hook.body, h_scope, io) }
          hook_ast = expand_node(parse_macro_generated_code(hook_src, "#{sc_n}::inherited", node))
          if hook_ast.is_a?(Crystal::Expressions)
            hook_prepend.concat(hook_ast.expressions)
          else
            hook_prepend << hook_ast
          end
        end
      end

      body_exprs = [] of Crystal::ASTNode
      body_exprs.concat(hook_prepend)
      if body = node.body
        norm_body = body.is_a?(Crystal::Expressions) ? body : Crystal::Expressions.new([body])
        exp_body = expand_node(norm_body)
        if exp_body.is_a?(Crystal::Expressions)
          body_exprs.concat(exp_body.expressions)
        else
          body_exprs << exp_body
        end
      end

      # Execute any `macro finished` hooks registered on this type (directly or via `include`)
      while !type_info.finished_hooks.empty?
        f_hooks = type_info.finished_hooks.dup
        type_info.finished_hooks.clear
        f_hooks.each do |fh|
          f_scope = make_default_scope
          f_scope["@type"] = MacroValue.type_val(type_info)
          f_src = String.build { |io| dump_macro_body(fh.body, f_scope, io) }
          f_ast = expand_node(parse_macro_generated_code(f_src, "#{cls_name}::finished", fh))
          if f_ast.is_a?(Crystal::Expressions)
            f_ast.expressions.each do |fe|
              register_generated_member_on_current_type(fe)
              body_exprs << fe
            end
          else
            register_generated_member_on_current_type(f_ast)
            body_exprs << f_ast
          end
        end
      end

      node.body = body_exprs.empty? ? Crystal::Nop.new : Crystal::Expressions.new(body_exprs)
      @current_type = old_type
      node
    end

    private def register_generated_member_on_current_type(node : Crystal::ASTNode) : Nil
      return unless ct = @current_type
      prescan_single_member(node, ct, [] of AnnotationInfo)
      nil
    end

    private def collect_unpack_vars_into_known(node : Crystal::ASTNode) : Nil
      case node
      when Crystal::Var
        @known_vars << node.name unless node.name.empty?
      when Crystal::Expressions
        node.expressions.each { |child| collect_unpack_vars_into_known(child) }
      when Crystal::Splat
        collect_unpack_vars_into_known(node.exp)
      end
      nil
    end

    private def expand_call_children(node : Crystal::Call) : Crystal::ASTNode
      if obj = node.obj
        node.obj = expand_node(obj)
      end
      node.args = node.args.map { |a| expand_node(a) }
      node.named_args.try(&.each { |na| na.value = expand_node(na.value) })
      if block = node.block
        if body = block.body
          saved_vars = @known_vars.dup
          block.args.each { |a| @known_vars << a.name unless a.name.empty? }
          block.unpacks.try(&.each_value { |u_exp| collect_unpack_vars_into_known(u_exp) })
          block.body = expand_node(body)
          @known_vars = saved_vars
        end
      end

      # Constant folding for .size / .length on ArrayLiteral
      if (node.name == "size" || node.name == "length") && node.args.empty?
        if (obj = node.obj)
          if obj.is_a?(Crystal::ArrayLiteral)
            return Crystal::NumberLiteral.new(obj.as(Crystal::ArrayLiteral).elements.size)
          elsif obj.is_a?(Crystal::Path)
            target_name = obj.names.last
            if target_name =~ /^[A-Z]/ && (arr_lit = @constant_arrays[target_name]?)
              return Crystal::NumberLiteral.new(arr_lit.elements.size)
            end
          end
        end
      end

      node
    end

    private def infer_literal_type_name(node : Crystal::ASTNode?) : String
      case node
      when Crystal::StringLiteral, Crystal::StringInterpolation then "String"
      when Crystal::BoolLiteral                                 then "Bool"
      when Crystal::CharLiteral                                 then "Char"
      when Crystal::SymbolLiteral                               then "Symbol"
      when Crystal::NumberLiteral
        if node.kind.f32? || node.kind.f64? || node.value.includes?(".")
          "Float32"
        elsif node.kind.u32? || node.kind.u64?
          "UInt32"
        else
          "Int32"
        end
      else
        "Object"
      end
    end

    private def upsert_ivar_info(
      type_info : TypeInfo,
      vname : String,
      tname : String,
      def_val : Crystal::ASTNode? = nil,
      anns : Array(AnnotationInfo) = [] of AnnotationInfo,
    ) : Nil
      if existing = type_info.instance_vars.find { |v| v.name == vname }
        if (existing.type_name == "Object" || existing.type_name.empty?) && tname != "Object" && !tname.empty?
          existing.type_name = tname
        end
        existing.default_value = def_val if def_val && existing.default_value.nil?
        anns.each do |a|
          existing.annotations << a unless existing.annotations.any? { |ea| ea.raw_node.same?(a.raw_node) }
        end
      else
        type_info.instance_vars << VarInfo.new(vname, tname, def_val, anns.dup)
      end
      nil
    end

    private def prescan_class_body(node : Crystal::ASTNode?, type_info : TypeInfo)
      return unless node
      nodes = node.is_a?(Crystal::Expressions) ? node.expressions : [node]
      pending_anns = [] of AnnotationInfo

      nodes.each do |child|
        if child.is_a?(Crystal::Annotation)
          pending_anns << AnnotationInfo.from_ast(child)
          next
        end
        anns = pending_anns.empty? ? ([] of AnnotationInfo) : pending_anns.dup
        pending_anns.clear unless child.is_a?(Crystal::Nop)
        prescan_single_member(child, type_info, anns)
      end
    end

    private def prescan_single_member(
      raw_child : Crystal::ASTNode,
      type_info : TypeInfo,
      anns : Array(AnnotationInfo),
    ) : Nil
      vis = "public"
      child = raw_child
      while child.is_a?(Crystal::VisibilityModifier)
        vis = case child.modifier
              when .private?   then "private"
              when .protected? then "protected"
              else                  "public"
              end
        child = child.exp
      end

      case child
      when Crystal::TypeDeclaration
        if child.var.is_a?(Crystal::InstanceVar)
          vname = child.var.to_s.gsub(/^@/, "")
          tname = child.declared_type.to_s
          upsert_ivar_info(type_info, vname, tname, child.value, anns)
        end
      when Crystal::Assign
        if child.target.is_a?(Crystal::InstanceVar)
          vname = child.target.to_s.gsub(/^@/, "")
          upsert_ivar_info(type_info, vname, infer_literal_type_name(child.value), child.value, anns)
        else
          t_str = child.target.to_s
          if t_str =~ /\A[A-Z]/
            type_info.constants << t_str unless type_info.constants.includes?(t_str)
            @constant_literals[t_str] = child.value
            @constant_literals["#{type_info.name}::#{t_str}"] = child.value
          end
        end
      when Crystal::Call
        if ["property", "getter", "setter", "property?", "getter?", "property!", "getter!"].includes?(child.name) && child.args.size > 0
          child.args.each do |arg_item|
            if arg_item.is_a?(Crystal::TypeDeclaration)
              vname = arg_item.var.to_s.gsub(/^@/, "")
              tname = arg_item.declared_type.to_s
              upsert_ivar_info(type_info, vname, tname, arg_item.value, anns)
            elsif arg_item.is_a?(Crystal::Assign)
              vname = arg_item.target.to_s.gsub(/^@/, "")
              upsert_ivar_info(type_info, vname, infer_literal_type_name(arg_item.value), arg_item.value, anns)
            else
              vname = arg_item.to_s.gsub(/^@/, "").gsub(/^:/, "")
              upsert_ivar_info(type_info, vname, "Object", nil, anns)
            end
          end
        end
      when Crystal::Def
        return if child.receiver # skip `def self.foo` from instance `@type.methods`
        arg_infos = child.args.map do |a|
          clean_int = a.name.gsub(/^@/, "")
          clean_ext = a.external_name.empty? ? clean_int : a.external_name.gsub(/^@/, "")
          r_str = a.restriction.try(&.to_s) || ""
          ArgInfo.new(clean_ext, clean_int, r_str, a.restriction, a.default_value)
        end
        ret_str = child.return_type.try(&.to_s) || ""
        has_blk = !child.block_arg.nil? || !child.block_arity.nil?
        def_vis = if vis != "public"
                    vis
                  else
                    case child.visibility
                    when .private?   then "private"
                    when .protected? then "protected"
                    else                  "public"
                    end
                  end
        m_info = MethodInfo.new(
          child.name,
          arg_infos,
          ret_str,
          child.return_type,
          def_vis,
          has_blk,
          child.body,
          anns.dup
        )
        unless type_info.methods.any? { |em| em.name == m_info.name && em.args.size == m_info.args.size && em.body.same?(m_info.body) }
          type_info.methods << m_info
        end
        child.args.each do |a|
          if a.name.starts_with?("@")
            vname = a.name.gsub(/^@/, "")
            tname = a.restriction.try(&.to_s) || infer_literal_type_name(a.default_value)
            upsert_ivar_info(type_info, vname, tname, a.default_value)
          end
        end
      end
      nil
    end

    private def is_macro_call?(call : Crystal::Call) : Bool
      is_citrine_bake_macro = (call.obj.nil? || call.obj.to_s == "Citrine") && [
        "bake",
        "bake_asset",
        "bake_file",
        "embed_file",
        "bake_texture",
        "bake_model",
        "bake_mesh",
        "bake_cd_track",
        "bake_stream",
        "bake_dvd_video",
        "bake_video",
        "bake_font",
        "bake_pack",
        "bake_spu2_sound",
        "disc_layout",
        "export_overlay",
        "zone_id",
        "disc_files",
        "run_tool",
      ].includes?(call.name)

      is_citrine_block_dsl = (call.obj.nil? || call.obj.to_s == "Citrine") && !call.block.nil? && [
        "overlay",
        "overlays",
        "native_descriptor!",
        "native_descriptor",
      ].includes?(call.name)

      is_citrine_bake_macro ||
        is_citrine_block_dsl ||
        (call.obj.nil? && ["record", "def_equals", "def_equals_and_hash", "fsm", "fsm!", "citrine_ecs", "citrine_ecs!"].includes?(call.name)) ||
        (call.obj.nil? && @macros.has_key?(call.name))
    end

    private def expand_call(call : Crystal::Call) : Crystal::ASTNode
      case call.name
      when "record"
        expand_record(call)
      when "def_equals", "def_equals_and_hash"
        expand_def_equals(call, with_hash: call.name == "def_equals_and_hash")
      when "citrine_ecs!", "citrine_ecs"
        expand_ecs(call)
      when "fsm!", "fsm"
        expand_fsm(call)
      when "bake", "bake_asset", "bake_file", "embed_file"
        expand_bake(call)
      when "bake_texture"
        expand_bake_texture(call)
      when "bake_model"
        expand_bake_model(call)
      when "bake_mesh"
        expand_bake_mesh(call)
      when "bake_cd_track"
        expand_bake_cd_track(call)
      when "bake_stream"
        expand_bake_stream(call)
      when "bake_dvd_video"
        expand_bake_dvd_video(call)
      when "bake_video"
        expand_bake_video(call)
      when "bake_font"
        expand_bake_font(call)
      when "bake_pack"
        expand_bake_pack(call)
      when "disc_layout"
        expand_disc_layout(call)
      when "export_overlay"
        expand_export_overlay(call)
      when "overlay"
        expand_overlay_dsl(call)
      when "overlays"
        expand_overlays_dsl(call)
      when "native_descriptor!", "native_descriptor"
        expand_native_descriptor(call)
      when "zone_id"
        expand_zone_id(call)
      when "bake_spu2_sound"
        expand_bake_spu2_sound(call)
      when "disc_files"
        expand_disc_files(call)
      when "run_tool"
        expand_run_tool(call)
      else
        if mac = @macros[call.name]?
          expand_user_macro(mac, call)
        else
          call
        end
      end
    end

    private def preload_macros_from_require(req_name : String) : Nil
      return if req_name == "citrine" || req_name.starts_with?("citrine/") || req_name.starts_with?("opal/")
      base_dir = @filename ? File.dirname(@filename.not_nil!) : @project_dir
      rel_path = req_name.ends_with?(".cr") ? req_name : "#{req_name}.cr"
      cand = File.expand_path(rel_path, base_dir)
      return unless File.file?(cand)
      return if @scanned_macro_files.includes?(cand)
      @scanned_macro_files << cand

      begin
        src = File.read(cand)
        p = Crystal::Parser.new(src)
        p.filename = cand
        sub_ast = p.parse
        collect_macros_from_ast(sub_ast, cand)
      rescue
      end
    end

    private def collect_macros_from_ast(node : Crystal::ASTNode, origin_file : String) : Nil
      case node
      when Crystal::Expressions
        node.expressions.each { |c| collect_macros_from_ast(c, origin_file) }
      when Crystal::ModuleDef
        if b = node.body
          collect_macros_from_ast(b, origin_file)
        end
      when Crystal::Macro
        if !["inherited", "included", "extended", "finished", "method_missing"].includes?(node.name)
          @macros[node.name] = node
          @macro_origins[node.name] = origin_file
        end
      when Crystal::Require
        old_fn = @filename
        @filename = origin_file
        preload_macros_from_require(node.string)
        @filename = old_fn
      end
    end

    private def eval_tool_arg_node(node : Crystal::ASTNode, scope : MacroScope) : String
      val = eval_macro_node(node, scope)
      val.to_raw_s
    end

    private def invoke_compile_time_run(
      run_call : Crystal::Call,
      scope : MacroScope,
      call_site : Crystal::ASTNode? = nil,
    ) : String
      return "" if run_call.args.empty?
      tool_path = eval_tool_arg_node(run_call.args[0], scope)
      tool_args = run_call.args[1..].map { |a| eval_tool_arg_node(a, scope) }
      ToolRunner.run(
        tool_path,
        tool_args,
        project_dir: @project_dir,
        caller_file: @filename,
        macro_def_file: @active_macro_origin,
        call_node: call_site || run_call,
        apply_manifest: true
      )
    end

    private def expand_macro_expression_in_scope(node : Crystal::MacroExpression, scope : MacroScope) : Crystal::ASTNode
      code_str = String.build do |io|
        dump_macro_body(node, scope, io)
      end
      parse_macro_generated_code(code_str, "macro expression", node)
    end

    private def expand_run_tool(call : Crystal::Call) : Crystal::ASTNode
      code_str = invoke_compile_time_run(call, make_default_scope, call)
      parse_macro_generated_code(code_str, "Citrine.run_tool", call)
    end

    # Expands user macro by binding positional, named, default, splat, and `&block` arguments into a `MacroScope`.
    private def expand_user_macro(mac : Crystal::Macro, call : Crystal::Call) : Crystal::ASTNode
      scope = make_default_scope

      splat_idx = mac.splat_index
      mac.args.each_with_index do |param, idx|
        if splat_idx && idx == splat_idx
          rest = idx < call.args.size ? call.args[idx..] : ([] of Crystal::ASTNode)
          scope[param.name] = MacroValue.array_val(rest.map { |r| MacroValue.from_ast(r).as(MacroValue) })
          next
        end

        actual_node : Crystal::ASTNode? = call.args[idx]?
        if actual_node.nil?
          if nargs = call.named_args
            if found_na = nargs.find { |na| na.name == param.name || na.name == param.external_name }
              actual_node = found_na.value
            end
          end
        end
        if actual_node.nil?
          actual_node = param.default_value
        end

        scope[param.name] = MacroValue.from_ast(actual_node)
      end

      if barg = mac.block_arg
        bname = barg.name.empty? ? "block" : barg.name
        scope[bname] = call.block ? MacroValue.ast_val(call.block.not_nil!) : MacroValue.nil_val
      elsif cblk = call.block
        scope["block"] = MacroValue.ast_val(cblk)
      end
      if cblk = call.block
        scope["__yield_block__"] = MacroValue.ast_val(cblk)
      end

      prev_origin = @active_macro_origin
      @active_macro_origin = @macro_origins[mac.name]?
      @@hygiene_counter += 1
      hygiene_id = @@hygiene_counter
      fresh_vars = {} of String => String
      code_str = begin
        String.build do |io|
          dump_macro_body(mac.body, scope, io, fresh_vars, hygiene_id)
        end
      ensure
        @active_macro_origin = prev_origin
      end

      parse_macro_generated_code(code_str, mac.name, call)
    end

    private def expand_macro_for(node : Crystal::MacroFor, scope : MacroScope) : Crystal::ASTNode
      var_name = node.vars.first?.try(&.name) || "item"
      exp_str = node.exp.to_s
      code_str = String.build do |io|
        dump_macro_for(node, scope, io, newline_between: true)
      end
      parse_macro_generated_code(code_str, "for #{var_name} in #{exp_str}", node)
    end

    private def dump_macro_for(
      node : Crystal::MacroFor,
      outer_scope : MacroScope,
      io : IO,
      newline_between : Bool = false,
      fresh_vars : Hash(String, String)? = nil,
      hygiene_id : Int32 = 0,
    )
      var0 = node.vars[0]?.try(&.name) || "item"
      var1 = node.vars[1]?.try(&.name)
      coll = eval_macro_node(node.exp, outer_scope)

      if coll.kind == MacroValue::Kind::HashVal
        coll.hash_entries.each_with_index do |(k, v), idx|
          iter_scope = MacroScope.new(outer_scope)
          if var1
            iter_scope[var0] = MacroValue.id_val(k)
            iter_scope[var1] = v
          else
            iter_scope[var0] = MacroValue.named_arg_val(k, v)
          end
          io << '\n' if newline_between && idx > 0
          dump_macro_body(node.body, iter_scope, io, fresh_vars, hygiene_id)
          propagate_outer_mutations(outer_scope, iter_scope, var0, var1)
        end
        return
      end

      items : Array(MacroValue) = case coll.kind
      when MacroValue::Kind::ArrayVal
        coll.array_items
      when MacroValue::Kind::AstVal
        if (an = coll.ast_node) && an.is_a?(Crystal::RangeLiteral)
          expand_range_items(an, outer_scope)
        elsif (an = coll.ast_node) && (an.is_a?(Crystal::ArrayLiteral) || an.is_a?(Crystal::TupleLiteral))
          an.elements.map { |e| MacroValue.from_ast(e).as(MacroValue) }
        else
          [] of MacroValue
        end
      else
        [] of MacroValue
      end

      items.each_with_index do |item_val, idx|
        iter_scope = MacroScope.new(outer_scope)
        iter_scope[var0] = item_val
        iter_scope[var1] = MacroValue.int_val(idx.to_i64) if var1
        io << '\n' if newline_between && idx > 0
        dump_macro_body(node.body, iter_scope, io, fresh_vars, hygiene_id)
        propagate_outer_mutations(outer_scope, iter_scope, var0, var1)
      end
    end

    # Propagates updates to outer accumulator variables (`{% bit_cursor = bit_cursor << 1 %}`) across loop iterations!
    private def propagate_outer_mutations(
      outer_scope : MacroScope,
      inner_scope : MacroScope,
      skip0 : String? = nil,
      skip1 : String? = nil,
    ) : Nil
      inner_scope.vars.each do |k, v|
        next if k == skip0 || k == skip1
        if outer_scope.has_key?(k)
          outer_scope[k] = v
        end
      end
      nil
    end

    private def expand_range_items(rng : Crystal::RangeLiteral, scope : MacroScope) : Array(MacroValue)
      f_v = eval_macro_node(rng.from, scope).to_i64?(@constant_literals)
      t_v = eval_macro_node(rng.to, scope).to_i64?(@constant_literals)
      return [] of MacroValue unless f_v && t_v
      out = [] of MacroValue
      cur = f_v
      limit = rng.exclusive? ? (t_v - 1) : t_v
      while cur <= limit && out.size < 4096
        out << MacroValue.int_val(cur)
        cur += 1
      end
      out
    end

    private def expand_macro_if(node : Crystal::MacroIf, scope : MacroScope) : Crystal::ASTNode
      cond_val = eval_macro_node(node.cond, scope)
      branch = cond_val.truthy? ? node.then : node.else
      return Crystal::Nop.new if branch.nil? || branch.is_a?(Crystal::Nop)
      code_str = String.build do |io|
        dump_macro_body(branch, scope, io)
      end
      parse_macro_generated_code(code_str, "macro if", node)
    end

    # Evaluates any Crystal compile-time macro expression inside `{{ ... }}` or `{% ... %}`.
    private def eval_macro_node(node : Crystal::ASTNode?, scope : MacroScope) : MacroValue
      return MacroValue.nil_val if node.nil? || node.is_a?(Crystal::NilLiteral) || node.is_a?(Crystal::Nop)

      case node
      when Crystal::Expressions
        if node.expressions.size == 1 && node.keyword.paren?
          return eval_macro_node(node.expressions[0], scope)
        end
        last = MacroValue.nil_val
        node.expressions.each do |e|
          last = eval_macro_node(e, scope)
        end
        last
      when Crystal::BoolLiteral
        MacroValue.bool_val(node.value)
      when Crystal::NumberLiteral
        MacroValue.from_ast(node)
      when Crystal::StringLiteral
        MacroValue.string_val(node.value, node)
      when Crystal::CharLiteral
        MacroValue.string_val(node.value.to_s, node)
      when Crystal::SymbolLiteral
        MacroValue.symbol_val(node.value, node)
      when Crystal::StringInterpolation
        s = String.build do |sb|
          node.expressions.each do |piece|
            if piece.is_a?(Crystal::StringLiteral)
              sb << piece.value
            else
              sb << eval_macro_node(piece, scope).to_raw_s
            end
          end
        end
        MacroValue.string_val(s)
      when Crystal::ArrayLiteral
        MacroValue.array_val(node.elements.map { |el| eval_macro_node(el, scope).as(MacroValue) })
      when Crystal::TupleLiteral
        MacroValue.array_val(node.elements.map { |el| eval_macro_node(el, scope).as(MacroValue) })
      when Crystal::NamedTupleLiteral
        MacroValue.hash_val(node.entries.map { |en| {en.key, eval_macro_node(en.value, scope)} })
      when Crystal::HashLiteral
        MacroValue.hash_val(node.entries.map { |en| {eval_macro_node(en.key, scope).to_raw_s, eval_macro_node(en.value, scope)} })
      when Crystal::RangeLiteral
        MacroValue.array_val(expand_range_items(node, scope))
      when Crystal::Var
        if v = scope[node.name]?
          v
        elsif arr = @constant_arrays[node.name]?
          MacroValue.from_ast(arr)
        elsif clit = @constant_literals[node.name]?
          MacroValue.from_ast(clit)
        else
          MacroValue.id_val(node.name, node)
        end
      when Crystal::InstanceVar
        if node.name == "@type"
          if v = scope["@type"]?
            return v
          elsif ct = @current_type
            return MacroValue.type_val(ct)
          end
        end
        MacroValue.id_val(node.name, node)
      when Crystal::Path
        full = node.names.join("::")
        if v = scope[full]?
          v
        elsif arr = (@constant_arrays[full]? || @constant_arrays[node.names.last]?)
          MacroValue.from_ast(arr)
        elsif clit = (@constant_literals[full]? || @constant_literals[node.names.last]?)
          MacroValue.from_ast(clit)
        else
          MacroValue.id_val(full, node)
        end
      when Crystal::Assign
        val = eval_macro_node(node.value, scope)
        scope[node.target.to_s] = val
        val
      when Crystal::OpAssign
        cur = eval_macro_node(node.target, scope)
        rhs = eval_macro_node(node.value, scope)
        res = eval_macro_binary_op(node.op, cur, rhs)
        scope[node.target.to_s] = res
        res
      when Crystal::Not
        MacroValue.bool_val(!eval_macro_node(node.exp, scope).truthy?)
      when Crystal::And
        lv = eval_macro_node(node.left, scope)
        lv.truthy? ? eval_macro_node(node.right, scope) : lv
      when Crystal::Or
        lv = eval_macro_node(node.left, scope)
        lv.truthy? ? lv : eval_macro_node(node.right, scope)
      when Crystal::If
        if eval_macro_node(node.cond, scope).truthy?
          eval_macro_node(node.then, scope)
        elsif el = node.else
          eval_macro_node(el, scope)
        else
          MacroValue.nil_val
        end
      when Crystal::Unless
        if !eval_macro_node(node.cond, scope).truthy?
          eval_macro_node(node.then, scope)
        elsif el = node.else
          eval_macro_node(el, scope)
        else
          MacroValue.nil_val
        end
      when Crystal::IsA
        recv_v = eval_macro_node(node.obj, scope)
        MacroValue.bool_val(recv_v.matches_macro_isa?(node.const.to_s))
      when Crystal::Splat
        sv = eval_macro_node(node.exp, scope)
        if sv.kind == MacroValue::Kind::ArrayVal
          MacroValue.id_val(sv.array_items.map(&.to_code_s).join(", "))
        else
          MacroValue.id_val(sv.to_code_s)
        end
      when Crystal::Yield
        if (yb = scope["__yield_block__"]?) && (bnode = yb.ast_node).is_a?(Crystal::Block)
          if bbody = bnode.body
            return MacroValue.id_val(bbody.to_s)
          end
        end
        MacroValue.nil_val
      when Crystal::Call
        eval_macro_call(node, scope)
      else
        MacroValue.from_ast(node)
      end
    end

    private def eval_macro_call(call : Crystal::Call, scope : MacroScope) : MacroValue
      # Top-level receiverless macro built-ins (`flag?`, `run`, `raise`, `p`, `puts`)
      if call.obj.nil?
        case call.name
        when "flag?"
          return MacroValue.bool_val(false) if call.args.empty?
          flg = eval_macro_node(call.args[0], scope).to_raw_s.gsub(/^:/, "")
          if flg == "release"
            return MacroValue.bool_val(@release_mode)
          elsif flg == "debug"
            return MacroValue.bool_val(!@release_mode)
          else
            return MacroValue.bool_val(["ps2", "mips", "r5900", "little_endian", "bits32"].includes?(flg))
          end
        when "run"
          run_out = invoke_compile_time_run(call, scope, call)
          return MacroValue.id_val(run_out)
        when "raise"
          msg = call.args.first? ? eval_macro_node(call.args[0], scope).to_raw_s : "Macro raise"
          loc = call.location
          raise ParseError.new(
            msg,
            filename: @filename,
            line_number: loc.try(&.line_number),
            column_number: loc.try(&.column_number)
          )
        end
      end

      return MacroValue.from_ast(call) unless recv_node = call.obj
      recv = eval_macro_node(recv_node, scope)
      mname = call.name

      # Universal methods on any MacroValue
      case mname
      when "nil?"
        return MacroValue.bool_val(recv.kind == MacroValue::Kind::NilVal) if call.args.empty?
      when "id"
        return MacroValue.id_val(recv.to_raw_s) if call.args.empty?
      when "stringify"
        return MacroValue.string_val(recv.to_stringify_s) if call.args.empty?
      when "symbolize"
        return MacroValue.symbol_val(recv.to_raw_s.gsub(/^:/, "")) if call.args.empty?
      when "class_name"
        return MacroValue.string_val(recv.macro_class_name) if call.args.empty?
      when "is_a?"
        if call.args.size == 1
          return MacroValue.bool_val(recv.matches_macro_isa?(call.args[0].to_s))
        end
      when "=="
        if call.args.size == 1
          rhs = eval_macro_node(call.args[0], scope)
          return MacroValue.bool_val(recv.equals_value?(rhs, @constant_literals))
        end
      when "!="
        if call.args.size == 1
          rhs = eval_macro_node(call.args[0], scope)
          return MacroValue.bool_val(!recv.equals_value?(rhs, @constant_literals))
        end
      end

      # Unary operators on numeric MacroValue
      if call.args.empty? && (mname == "-" || mname == "+" || mname == "~")
        if iv = recv.to_i64?(@constant_literals)
          return case mname
          when "-" then MacroValue.int_val(-iv)
          when "~" then MacroValue.int_val(~iv)
          else          MacroValue.int_val(iv)
          end
        end
      end

      # Block collection iterators on ArrayVal (`map`, `select`, `reject`, `any?`, `all?`, `none?`, `find`)
      if (blk = call.block) && recv.kind == MacroValue::Kind::ArrayVal
        return eval_macro_array_block_call(mname, recv.array_items, blk, scope)
      end

      # Type-specific methods
      case recv.kind
      when MacroValue::Kind::TypeVal
        ti = recv.type_info.not_nil!
        case mname
        when "name"
          return MacroValue.id_val(ti.name)
        when "instance_vars"
          return MacroValue.array_val(ti.instance_vars.map { |iv| MacroValue.var_meta_val(iv).as(MacroValue) })
        when "methods"
          return MacroValue.array_val(ti.methods.map { |mi| MacroValue.method_meta_val(mi).as(MacroValue) })
        when "constants"
          return MacroValue.array_val(ti.constants.map { |c| MacroValue.id_val(c).as(MacroValue) })
        when "has_constant?"
          q = call.args.first? ? eval_macro_node(call.args[0], scope).to_raw_s : ""
          return MacroValue.bool_val(ti.constants.includes?(q))
        when "superclass"
          return ti.superclass_name ? MacroValue.id_val(ti.superclass_name.not_nil!) : MacroValue.nil_val
        when "struct?"
          return MacroValue.bool_val(ti.is_struct)
        when "class?"
          return MacroValue.bool_val(!ti.is_struct)
        when "annotation"
          return MacroValue.nil_val if call.args.empty?
          found = ti.annotation(call.args[0].to_s)
          return found ? MacroValue.annotation_val(found) : MacroValue.nil_val
        when "annotations"
          if call.args.empty?
            return MacroValue.array_val(ti.annotations.map { |a| MacroValue.annotation_val(a).as(MacroValue) })
          end
          return MacroValue.array_val(ti.annotations_for(call.args[0].to_s).map { |a| MacroValue.annotation_val(a).as(MacroValue) })
        end
      when MacroValue::Kind::VarMetaVal
        vi = recv.var_info.not_nil!
        case mname
        when "name"
          return MacroValue.id_val(vi.name)
        when "type"
          return MacroValue.id_val(vi.type_name)
        when "default_value"
          return vi.default_value ? MacroValue.from_ast(vi.default_value) : MacroValue.nil_val
        when "has_default_value?"
          return MacroValue.bool_val(vi.has_default_value?)
        when "annotation"
          return MacroValue.nil_val if call.args.empty?
          found = vi.annotation(call.args[0].to_s)
          return found ? MacroValue.annotation_val(found) : MacroValue.nil_val
        when "annotations"
          if call.args.empty?
            return MacroValue.array_val(vi.annotations.map { |a| MacroValue.annotation_val(a).as(MacroValue) })
          end
          return MacroValue.array_val(vi.annotations_for(call.args[0].to_s).map { |a| MacroValue.annotation_val(a).as(MacroValue) })
        end
      when MacroValue::Kind::MethodMetaVal
        mi = recv.method_info.not_nil!
        case mname
        when "name"
          return MacroValue.id_val(mi.name)
        when "args"
          return MacroValue.array_val(mi.args.map { |ai| MacroValue.arg_meta_val(ai).as(MacroValue) })
        when "return_type"
          return mi.return_type.empty? ? MacroValue.nil_val : MacroValue.id_val(mi.return_type)
        when "visibility"
          return MacroValue.symbol_val(mi.visibility)
        when "accepts_block?"
          return MacroValue.bool_val(mi.accepts_block)
        when "body"
          return mi.body ? MacroValue.from_ast(mi.body) : MacroValue.nil_val
        when "annotation"
          return MacroValue.nil_val if call.args.empty?
          found = mi.annotation(call.args[0].to_s)
          return found ? MacroValue.annotation_val(found) : MacroValue.nil_val
        when "annotations"
          if call.args.empty?
            return MacroValue.array_val(mi.annotations.map { |a| MacroValue.annotation_val(a).as(MacroValue) })
          end
          return MacroValue.array_val(mi.annotations_for(call.args[0].to_s).map { |a| MacroValue.annotation_val(a).as(MacroValue) })
        end
      when MacroValue::Kind::ArgMetaVal
        ai = recv.arg_info.not_nil!
        case mname
        when "name"
          return MacroValue.id_val(ai.name)
        when "internal_name"
          return MacroValue.id_val(ai.internal_name)
        when "restriction", "type"
          return ai.restriction.empty? ? MacroValue.nil_val : MacroValue.id_val(ai.restriction)
        when "default_value"
          return ai.default_value ? MacroValue.from_ast(ai.default_value) : MacroValue.nil_val
        when "has_default_value?"
          return MacroValue.bool_val(ai.has_default_value?)
        end
      when MacroValue::Kind::AnnotationVal
        ani = recv.ann_info.not_nil!
        case mname
        when "[]"
          return MacroValue.nil_val if call.args.empty?
          kval = eval_macro_node(call.args[0], scope)
          if (idx = kval.to_i64?(@constant_literals)) && kval.kind == MacroValue::Kind::IntVal
            i = idx.to_i
            i += ani.args.size if i < 0
            return (i >= 0 && i < ani.args.size) ? MacroValue.from_ast(ani.args[i]) : MacroValue.nil_val
          else
            k_s = kval.to_raw_s.gsub(/^:/, "")
            return ani.named_args.has_key?(k_s) ? MacroValue.from_ast(ani.named_args[k_s]) : MacroValue.nil_val
          end
        when "args"
          return MacroValue.array_val(ani.args.map { |a| MacroValue.from_ast(a).as(MacroValue) })
        when "named_args"
          return MacroValue.hash_val(ani.named_entries.map { |(k, v)| {k, MacroValue.from_ast(v)} })
        when "name"
          return MacroValue.id_val(ani.name)
        end
      when MacroValue::Kind::NamedArgVal
        case mname
        when "name"
          return MacroValue.id_val(recv.str_val)
        when "value"
          return recv.array_items[0]
        end
      when MacroValue::Kind::ArrayVal
        items = recv.array_items
        case mname
        when "size", "length"
          return MacroValue.int_val(items.size.to_i64)
        when "empty?"
          return MacroValue.bool_val(items.empty?)
        when "first"
          return items.first? || MacroValue.nil_val
        when "last"
          return items.last? || MacroValue.nil_val
        when "splat"
          return MacroValue.id_val(items.map(&.to_code_s).join(", "))
        when "uniq"
          seen = Set(String).new
          acc_out = [] of MacroValue
          items.each do |it|
            k = "#{it.kind}:#{it.to_code_s}"
            unless seen.includes?(k)
              seen << k
              acc_out << it
            end
          end
          return MacroValue.array_val(acc_out)
        when "includes?"
          return MacroValue.bool_val(false) if call.args.empty?
          q = eval_macro_node(call.args[0], scope)
          return MacroValue.bool_val(items.any?(&.equals_value?(q, @constant_literals)))
        when "join"
          sep = call.args.first? ? eval_macro_node(call.args[0], scope).to_raw_s : ""
          return MacroValue.string_val(items.map(&.to_raw_s).join(sep))
        when "<<"
          if call.args.size == 1
            items << eval_macro_node(call.args[0], scope)
            return recv
          end
        when "+"
          if call.args.size == 1
            rhs = eval_macro_node(call.args[0], scope)
            if rhs.kind == MacroValue::Kind::ArrayVal
              return MacroValue.array_val(items + rhs.array_items)
            end
          end
        when "[]", "[]?"
          if call.args.size == 1
            idx_v = eval_macro_node(call.args[0], scope)
            if i64 = idx_v.to_i64?(@constant_literals)
              i = i64.to_i
              i += items.size if i < 0
              return (i >= 0 && i < items.size) ? items[i] : MacroValue.nil_val
            end
          end
        end
      when MacroValue::Kind::HashVal
        entries = recv.hash_entries
        case mname
        when "size", "length"
          return MacroValue.int_val(entries.size.to_i64)
        when "empty?"
          return MacroValue.bool_val(entries.empty?)
        when "keys"
          return MacroValue.array_val(entries.map { |(k, _)| MacroValue.id_val(k).as(MacroValue) })
        when "values"
          return MacroValue.array_val(entries.map { |(_, v)| v })
        when "has_key?"
          return MacroValue.bool_val(false) if call.args.empty?
          k = eval_macro_node(call.args[0], scope).to_raw_s.gsub(/^:/, "")
          return MacroValue.bool_val(entries.any? { |(ek, _)| ek == k })
        when "[]", "[]?"
          return MacroValue.nil_val if call.args.empty?
          k = eval_macro_node(call.args[0], scope).to_raw_s.gsub(/^:/, "")
          found = entries.find { |(ek, _)| ek == k }
          return found ? found[1] : MacroValue.nil_val
        when "[]="
          if call.args.size == 2
            k = eval_macro_node(call.args[0], scope).to_raw_s.gsub(/^:/, "")
            v = eval_macro_node(call.args[1], scope)
            existing_i = entries.index { |(ek, _)| ek == k }
            if existing_i
              entries[existing_i] = {k, v}
            else
              entries << {k, v}
            end
            return v
          end
        end
      when MacroValue::Kind::AstVal
        if ast_res = eval_macro_ast_reflection(recv.ast_node.not_nil!, mname, call, scope)
          return ast_res
        end
      end

      # String / MacroId / Symbol methods
      if recv.text_like?
        if str_res = eval_macro_text_method(recv, mname, call, scope)
          return str_res
        end
      end

      # Binary arithmetic / bitwise / comparison operators
      if call.args.size == 1 && ["+", "-", "*", "/", "//", "%", "<<", ">>", "|", "&", "^", "**", "<", "<=", ">", ">="].includes?(mname)
        rhs = eval_macro_node(call.args[0], scope)
        return eval_macro_binary_op(mname, recv, rhs)
      end

      MacroValue.from_ast(call)
    end

    private def eval_macro_array_block_call(
      mname : String,
      items : Array(MacroValue),
      blk : Crystal::Block,
      outer_scope : MacroScope,
    ) : MacroValue
      bvar0 = blk.args[0]?.try(&.name) || "it"
      bvar1 = blk.args[1]?.try(&.name)
      case mname
      when "map"
        acc_out = Array(MacroValue).new(items.size)
        items.each_with_index do |it, idx|
          bscope = MacroScope.new(outer_scope)
          bscope[bvar0] = it
          bscope[bvar1] = MacroValue.int_val(idx.to_i64) if bvar1
          acc_out << eval_macro_node(blk.body, bscope)
        end
        MacroValue.array_val(acc_out)
      when "select", "find_all"
        acc_out = [] of MacroValue
        items.each_with_index do |it, idx|
          bscope = MacroScope.new(outer_scope)
          bscope[bvar0] = it
          bscope[bvar1] = MacroValue.int_val(idx.to_i64) if bvar1
          acc_out << it if eval_macro_node(blk.body, bscope).truthy?
        end
        MacroValue.array_val(acc_out)
      when "reject"
        acc_out = [] of MacroValue
        items.each_with_index do |it, idx|
          bscope = MacroScope.new(outer_scope)
          bscope[bvar0] = it
          bscope[bvar1] = MacroValue.int_val(idx.to_i64) if bvar1
          acc_out << it unless eval_macro_node(blk.body, bscope).truthy?
        end
        MacroValue.array_val(acc_out)
      when "any?"
        res = items.each_with_index.any? do |(it, idx)|
          bscope = MacroScope.new(outer_scope)
          bscope[bvar0] = it
          bscope[bvar1] = MacroValue.int_val(idx.to_i64) if bvar1
          eval_macro_node(blk.body, bscope).truthy?
        end
        MacroValue.bool_val(res)
      when "all?"
        res = items.each_with_index.all? do |(it, idx)|
          bscope = MacroScope.new(outer_scope)
          bscope[bvar0] = it
          bscope[bvar1] = MacroValue.int_val(idx.to_i64) if bvar1
          eval_macro_node(blk.body, bscope).truthy?
        end
        MacroValue.bool_val(res)
      when "none?"
        res = items.each_with_index.none? do |(it, idx)|
          bscope = MacroScope.new(outer_scope)
          bscope[bvar0] = it
          bscope[bvar1] = MacroValue.int_val(idx.to_i64) if bvar1
          eval_macro_node(blk.body, bscope).truthy?
        end
        MacroValue.bool_val(res)
      when "find"
        items.each_with_index do |it, idx|
          bscope = MacroScope.new(outer_scope)
          bscope[bvar0] = it
          bscope[bvar1] = MacroValue.int_val(idx.to_i64) if bvar1
          return it if eval_macro_node(blk.body, bscope).truthy?
        end
        MacroValue.nil_val
      else
        MacroValue.array_val(items)
      end
    end

    private def eval_macro_ast_reflection(
      raw_node : Crystal::ASTNode,
      mname : String,
      call : Crystal::Call,
      scope : MacroScope,
    ) : MacroValue?
      node = raw_node
      while node.is_a?(Crystal::Expressions) && node.expressions.size == 1 && node.keyword.paren?
        node = node.expressions[0]
      end

      if mname == "expressions" && call.args.empty?
        if node.is_a?(Crystal::Expressions)
          return MacroValue.array_val(node.expressions.map { |e| MacroValue.from_ast(e).as(MacroValue) })
        else
          return MacroValue.array_val([MacroValue.from_ast(node)])
        end
      end

      case node
      when Crystal::Block
        case mname
        when "body"
          return MacroValue.from_ast(node.body)
        when "args"
          return MacroValue.array_val(node.args.map { |a| MacroValue.id_val(a.name, a).as(MacroValue) })
        end
      when Crystal::Call
        case mname
        when "name"
          return MacroValue.id_val(node.name)
        when "obj", "receiver"
          return node.obj ? MacroValue.from_ast(node.obj) : MacroValue.nil_val
        when "args"
          return MacroValue.array_val(node.args.map { |a| MacroValue.from_ast(a).as(MacroValue) })
        when "named_args"
          nlist = [] of MacroValue
          if nas = node.named_args
            nas.each do |na|
              nlist << MacroValue.named_arg_val(na.name, MacroValue.from_ast(na.value))
            end
          end
          return MacroValue.array_val(nlist)
        when "block"
          return node.block ? MacroValue.ast_val(node.block.not_nil!) : MacroValue.nil_val
        end
      when Crystal::Assign
        case mname
        when "target" then return MacroValue.from_ast(node.target)
        when "value"  then return MacroValue.from_ast(node.value)
        end
      when Crystal::TypeDeclaration
        case mname
        when "var"                   then return MacroValue.from_ast(node.var)
        when "type", "declared_type" then return MacroValue.from_ast(node.declared_type)
        when "value"                 then return node.value ? MacroValue.from_ast(node.value) : MacroValue.nil_val
        end
      when Crystal::Path
        case mname
        when "names"   then return MacroValue.array_val(node.names.map { |n| MacroValue.id_val(n).as(MacroValue) })
        when "global?" then return MacroValue.bool_val(node.global?)
        end
      when Crystal::Var
        return MacroValue.id_val(node.name) if mname == "name"
      when Crystal::InstanceVar
        return MacroValue.id_val(node.name) if mname == "name"
      end
      nil
    end

    private def eval_macro_text_method(
      recv : MacroValue,
      mname : String,
      call : Crystal::Call,
      scope : MacroScope,
    ) : MacroValue?
      s = recv.to_raw_s
      keep_id = (recv.kind == MacroValue::Kind::IdVal)
      wrap_text = ->(res : String) : MacroValue {
        keep_id ? MacroValue.id_val(res) : MacroValue.string_val(res)
      }

      case mname
      when "upcase"
        return wrap_text.call(s.upcase) if call.args.empty?
      when "downcase"
        return wrap_text.call(s.downcase) if call.args.empty?
      when "camelcase"
        return wrap_text.call(s.camelcase) if call.args.empty?
      when "underscore"
        return wrap_text.call(s.underscore) if call.args.empty?
      when "strip"
        return wrap_text.call(s.strip) if call.args.empty?
      when "chomp"
        if call.args.size == 1
          suf = eval_macro_node(call.args[0], scope).to_raw_s
          return wrap_text.call(s.chomp(suf))
        end
        return wrap_text.call(s.chomp) if call.args.empty?
      when "rchop"
        return wrap_text.call(s.rchop) if call.args.empty?
      when "lchop"
        return wrap_text.call(s.lchop) if call.args.empty?
      when "[]", "[]?"
        if call.args.size == 1
          a0 = call.args[0]
          if a0.is_a?(Crystal::RangeLiteral)
            b_i = eval_macro_node(a0.from, scope).to_i64?(@constant_literals).try(&.to_i) || 0
            e_i = eval_macro_node(a0.to, scope).to_i64?(@constant_literals).try(&.to_i) || (s.size - 1)
            rng = a0.exclusive? ? (b_i...e_i) : (b_i..e_i)
            sliced = s[rng]?
            return sliced ? wrap_text.call(sliced) : (mname == "[]?" ? MacroValue.nil_val : wrap_text.call(""))
          elsif idx64 = eval_macro_node(a0, scope).to_i64?(@constant_literals)
            idx_i = idx64.to_i
            idx_i += s.size if idx_i < 0
            if idx_i >= 0 && idx_i < s.size
              return wrap_text.call(s[idx_i].to_s)
            else
              return mname == "[]?" ? MacroValue.nil_val : wrap_text.call("")
            end
          end
        elsif call.args.size == 2
          st_i = eval_macro_node(call.args[0], scope).to_i64?(@constant_literals).try(&.to_i) || 0
          cn_i = eval_macro_node(call.args[1], scope).to_i64?(@constant_literals).try(&.to_i) || 0
          sliced2 = s[st_i, cn_i]?
          return sliced2 ? wrap_text.call(sliced2) : (mname == "[]?" ? MacroValue.nil_val : wrap_text.call(""))
        end
      when "size", "bytesize", "length"
        return MacroValue.int_val(s.size.to_i64) if call.args.empty?
      when "empty?"
        return MacroValue.bool_val(s.empty?) if call.args.empty?
      when "starts_with?"
        if call.args.size == 1
          return MacroValue.bool_val(s.starts_with?(eval_macro_node(call.args[0], scope).to_raw_s))
        end
      when "ends_with?"
        if call.args.size == 1
          return MacroValue.bool_val(s.ends_with?(eval_macro_node(call.args[0], scope).to_raw_s))
        end
      when "includes?"
        if call.args.size == 1
          return MacroValue.bool_val(s.includes?(eval_macro_node(call.args[0], scope).to_raw_s))
        end
      when "split"
        sep = call.args.first? ? eval_macro_node(call.args[0], scope).to_raw_s : " "
        return MacroValue.array_val(s.split(sep).map { |p| MacroValue.string_val(p).as(MacroValue) })
      when "tr"
        if call.args.size == 2
          a = eval_macro_node(call.args[0], scope).to_raw_s
          b = eval_macro_node(call.args[1], scope).to_raw_s
          return wrap_text.call(s.tr(a, b))
        end
      when "gsub"
        if call.args.size == 2
          a0 = call.args[0]
          rep = eval_macro_node(call.args[1], scope).to_raw_s
          if a0.is_a?(Crystal::RegexLiteral) && a0.value.is_a?(Crystal::StringLiteral)
            rx = Regex.new(a0.value.as(Crystal::StringLiteral).value)
            return wrap_text.call(s.gsub(rx, rep))
          else
            pat = eval_macro_node(a0, scope).to_raw_s
            return wrap_text.call(s.gsub(pat, rep))
          end
        end
      when "+"
        if call.args.size == 1
          rhs = eval_macro_node(call.args[0], scope)
          return wrap_text.call(s + rhs.to_raw_s)
        end
      end
      nil
    end

    private def eval_macro_binary_op(op : String, lhs : MacroValue, rhs : MacroValue) : MacroValue
      if op == "+" && (lhs.kind == MacroValue::Kind::StringVal || rhs.kind == MacroValue::Kind::StringVal)
        return MacroValue.string_val(lhs.to_raw_s + rhs.to_raw_s)
      end
      if op == "+" && lhs.kind == MacroValue::Kind::IdVal
        return MacroValue.id_val(lhs.to_raw_s + rhs.to_raw_s)
      end
      if op == "+" && lhs.kind == MacroValue::Kind::ArrayVal && rhs.kind == MacroValue::Kind::ArrayVal
        return MacroValue.array_val(lhs.array_items + rhs.array_items)
      end

      li = lhs.to_i64?(@constant_literals)
      ri = rhs.to_i64?(@constant_literals)
      if li && ri
        return case op
        when "+"       then MacroValue.int_val(li + ri)
        when "-"       then MacroValue.int_val(li - ri)
        when "*"       then MacroValue.int_val(li * ri)
        when "/", "//" then ri != 0 ? MacroValue.int_val(li // ri) : MacroValue.int_val(0_i64)
        when "%"       then ri != 0 ? MacroValue.int_val(li % ri) : MacroValue.int_val(0_i64)
        when "<<"      then MacroValue.int_val(li << ri.to_i)
        when ">>"      then MacroValue.int_val(li >> ri.to_i)
        when "|"       then MacroValue.int_val(li | ri)
        when "&"       then MacroValue.int_val(li & ri)
        when "^"       then MacroValue.int_val(li ^ ri)
        when "**"      then MacroValue.int_val(ri >= 0 ? (li ** ri) : 0_i64)
        when "<"       then MacroValue.bool_val(li < ri)
        when "<="      then MacroValue.bool_val(li <= ri)
        when ">"       then MacroValue.bool_val(li > ri)
        when ">="      then MacroValue.bool_val(li >= ri)
        else                MacroValue.int_val(0_i64)
        end
      end

      case op
      when "<"  then MacroValue.bool_val(lhs.to_raw_s < rhs.to_raw_s)
      when "<=" then MacroValue.bool_val(lhs.to_raw_s <= rhs.to_raw_s)
      when ">"  then MacroValue.bool_val(lhs.to_raw_s > rhs.to_raw_s)
      when ">=" then MacroValue.bool_val(lhs.to_raw_s >= rhs.to_raw_s)
      else           MacroValue.id_val("#{lhs.to_code_s} #{op} #{rhs.to_code_s}")
      end
    end

    # Expands `record Point, x : Int32, y : Int32 = 0 do ... end` into an immutable value `struct`
    private def expand_record(call : Crystal::Call) : Crystal::ASTNode
      return call if call.args.empty?
      rec_name = call.args[0].to_s
      body_nodes = [] of Crystal::ASTNode
      init_args = [] of Crystal::Arg

      call.args[1..-1].each do |field_spec|
        case field_spec
        when Crystal::TypeDeclaration
          fname = field_spec.var.to_s.gsub(/^@/, "")
          ftype = field_spec.declared_type
          def_val = field_spec.value
          getter_decl = Crystal::TypeDeclaration.new(Crystal::Var.new(fname), ftype)
          body_nodes << Crystal::Call.new(nil, "getter", [getter_decl] of Crystal::ASTNode)
          init_args << Crystal::Arg.new("@#{fname}", default_value: def_val, restriction: ftype)
        when Crystal::Assign
          fname = field_spec.target.to_s.gsub(/^@/, "")
          def_val = field_spec.value
          body_nodes << Crystal::Call.new(nil, "getter", [Crystal::Var.new(fname)] of Crystal::ASTNode)
          init_args << Crystal::Arg.new("@#{fname}", default_value: def_val)
        else
          fname = field_spec.to_s.gsub(/^@/, "").gsub(/^:/, "")
          body_nodes << Crystal::Call.new(nil, "getter", [Crystal::Var.new(fname)] of Crystal::ASTNode)
          init_args << Crystal::Arg.new("@#{fname}")
        end
      end

      body_nodes << Crystal::Def.new("initialize", init_args, Crystal::Nop.new)
      if blk = call.block
        if b_body = blk.body
          if b_body.is_a?(Crystal::Expressions)
            body_nodes.concat(b_body.expressions)
          else
            body_nodes << b_body
          end
        end
      end

      Crystal::ClassDef.new(Crystal::Path.new([rec_name]), Crystal::Expressions.new(body_nodes), struct: true)
    end

    private def dump_macro_body(
      node : Crystal::ASTNode,
      scope : MacroScope,
      io : IO,
      fresh_vars : Hash(String, String)? = nil,
      hygiene_id : Int32 = 0,
    )
      case node
      when Crystal::Expressions
        node.expressions.each { |child| dump_macro_body(child, scope, io, fresh_vars, hygiene_id) }
      when Crystal::MacroLiteral
        io << node.value
      when Crystal::MacroVar
        fv = fresh_vars || ({} of String => String)
        hid = hygiene_id > 0 ? hygiene_id : (@@hygiene_counter += 1)
        suffix = if exps = node.exps
                   "_" + exps.map { |e| eval_macro_node(e, scope).to_raw_s.gsub(/[^A-Za-z0-9_]/, "_") }.join("_")
                 else
                   ""
                 end
        key = "#{node.name}#{suffix}"
        mapped = fv[key] ||= "__macro_var_#{hid}_#{key}"
        io << mapped
      when Crystal::MacroExpression
        if exp = node.exp
          val = eval_macro_node(exp, scope)
          if node.output?
            io << val.to_code_s
          end
        end
      when Crystal::MacroIf
        if eval_macro_node(node.cond, scope).truthy?
          dump_macro_body(node.then, scope, io, fresh_vars, hygiene_id)
        elsif node_else = node.else
          dump_macro_body(node_else, scope, io, fresh_vars, hygiene_id)
        end
      when Crystal::MacroVerbatim
        dump_verbatim_body(node.exp, io)
      when Crystal::MacroFor
        dump_macro_for(node, scope, io, false, fresh_vars, hygiene_id)
      when Crystal::Var
        if v = scope[node.name]?
          io << v.to_code_s
        else
          io << node.to_s
        end
      else
        io << node.to_s
      end
    end

    private def dump_verbatim_body(node : Crystal::ASTNode, io : IO)
      case node
      when Crystal::Expressions
        node.expressions.each { |child| dump_verbatim_body(child, io) }
      when Crystal::MacroLiteral
        io << node.value
      when Crystal::MacroExpression
        if node.output?
          io << "{{" << node.exp.to_s << "}}"
        else
          io << "{% " << node.exp.to_s << " %}"
        end
      when Crystal::MacroVerbatim
        dump_verbatim_body(node.exp, io)
      else
        io << node.to_s
      end
    end

    # Expands citrine_ecs! into typed component structs, ID constants, and archetype bitmasks
    private def expand_ecs(call : Crystal::Call) : Crystal::ASTNode
      block = call.block
      return call unless block

      exprs = [] of Crystal::ASTNode
      component_names = [] of String

      if body = block.body
        body_nodes = body.is_a?(Crystal::Expressions) ? body.expressions : [body]
        body_nodes.each do |child|
          if child.is_a?(Crystal::Call) && (child.name == "component" || child.name == "entity")
            if first_arg = child.args.first?
              cname = first_arg.to_s
              bit_shift = component_names.size
              component_names << cname
              exprs << Crystal::Assign.new(
                Crystal::Var.new("COMPONENT_#{cname.upcase}"),
                Crystal::NumberLiteral.new(component_names.size)
              )
              if bit_shift < 30
                exprs << Crystal::Assign.new(
                  Crystal::Var.new("MASK_#{cname.upcase}"),
                  Crystal::NumberLiteral.new(1 << bit_shift)
                )
              end
              if (nargs = child.named_args) && !nargs.empty? && cname =~ /\A[A-Z]\w*\z/
                struct_src = String.build do |io|
                  io << "struct " << cname << "\n"
                  nargs.each do |na|
                    io << "  property " << na.name << " : " << na.value.to_s << "\n"
                  end
                  io << "  def initialize("
                  nargs.each_with_index do |na, idx|
                    io << ", " if idx > 0
                    io << "@" << na.name << " : " << na.value.to_s
                  end
                  io << ")\n  end\nend\n"
                end
                struct_ast = expand(parse_macro_generated_code(struct_src, "citrine_ecs!(#{cname})", child))
                exprs << struct_ast
              end
            end
          end
        end
      end

      # Emit total component count
      exprs << Crystal::Assign.new(
        Crystal::Var.new("TOTAL_COMPONENTS"),
        Crystal::NumberLiteral.new(component_names.size)
      )

      Crystal::Expressions.new(exprs)
    end

    # Expands fsm! BossAI, initial: :idle do ... end
    private def expand_fsm(call : Crystal::Call) : Crystal::ASTNode
      block = call.block
      return call unless block

      fsm_name = call.args.first?.try(&.to_s) || "FSM"
      var_name = "#{fsm_name.underscore}_state"

      exprs = [] of Crystal::ASTNode
      state_names = [] of String

      if body = block.body
        body_nodes = body.is_a?(Crystal::Expressions) ? body.expressions : [body]
        body_nodes.each do |child|
          if child.is_a?(Crystal::Call) && child.name == "state"
            if s_arg = child.args.first?
              s_name = s_arg.to_s.gsub(/^:/, "")
              state_names << s_name
              # STATE_<NAME> = idx
              exprs << Crystal::Assign.new(
                Crystal::Var.new("STATE_#{s_name.upcase}"),
                Crystal::NumberLiteral.new(state_names.size - 1)
              )
            end
          end
        end
      end

      # Initial state assignment
      exprs << Crystal::Assign.new(
        Crystal::Var.new(var_name),
        Crystal::NumberLiteral.new(0)
      )

      Crystal::Expressions.new(exprs)
    end

    private def resolve_asset_path(rel_path : String) : String
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      File.expand_path(rel_path, base_dir)
    end

    private def expand_def_equals(call : Crystal::Call, with_hash : Bool = false) : Crystal::ASTNode
      fields = call.args.map do |a|
        s = a.to_s.strip
        s.starts_with?("@") ? s[1..-1] : s.lchop(':')
      end
      t_restrict = @current_type.try(&.name)
      code = String.build do |io|
        if tr = t_restrict
          io << "def ==(other : " << tr << ") : Bool\n"
        else
          io << "def ==(other) : Bool\n"
        end
        if fields.empty?
          io << "  true\n"
        else
          conds = fields.map { |f| "@#{f} == other.@#{f}" }.join(" && ")
          io << "  " << conds << "\n"
        end
        io << "end\n"
        if with_hash
          io << "def hash : Int32\n"
          if fields.empty?
            io << "  0\n"
          else
            h_terms = fields.map_with_index { |f, idx| "(@#{f}.to_s.bytesize * #{31 + idx * 17})" }.join(" ^ ")
            io << "  " << h_terms << "\n"
          end
          io << "end\n"
        end
      end
      parse_macro_generated_code(code, call.name, call)
    end

    private def expand_bake(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      arg0 = call.args[0]
      src_rel = arg0.is_a?(Crystal::StringLiteral) ? arg0.value : extract_macro_str(arg0)
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil
      is_loose = false
      call.named_args.try(&.each do |na|
        case na.name
        when "as", "target"
          target_rel = extract_macro_str(na.value)
        when "loose"
          is_loose = (na.value.to_s == "true")
        end
      end)

      full_src = resolve_asset_path(src_rel)
      meta = {} of String => String
      meta["loose"] = "true" if is_loose
      asset = Citrine::ISO::DiscManifest.current.add_file(full_src, target_rel, meta)
      if is_loose
        Citrine::ISO::DiscManifest.current.add_loose_pattern(asset.target_name)
      end
      Crystal::StringLiteral.new(asset.target_name)
    end

    private def expand_bake_texture(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      arg0 = call.args[0]
      src_rel = arg0.is_a?(Crystal::StringLiteral) ? arg0.value : arg0.to_s
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil
      width = (call.args.size > 2 && call.args[2].is_a?(Crystal::NumberLiteral)) ? call.args[2].as(Crystal::NumberLiteral).value.to_i : 128
      height = (call.args.size > 3 && call.args[3].is_a?(Crystal::NumberLiteral)) ? call.args[3].as(Crystal::NumberLiteral).value.to_i : 128
      clut = (call.args.size > 4 && call.args[4].is_a?(Crystal::NumberLiteral)) ? call.args[4].as(Crystal::NumberLiteral).value.to_i : 8

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_target = target_rel || File.basename(src_rel).sub(/\.(png|jpg|jpeg|bmp)$/i, ".cbt")
      out_full = File.join(base_dir, out_target)

      # Convert if source is an image and target is .cbt and target is missing, stale, or mismatched dimensions
      if File.exists?(full_src)
        ext = File.extname(full_src).downcase
        if [".png", ".jpg", ".jpeg", ".bmp"].includes?(ext) && out_full.ends_with?(".cbt")
          dim_mismatch = false
          if File.exists?(out_full) && File.size(out_full) >= 10
            hdr = Bytes.new(10)
            if (File.open(out_full) { |f| f.read_fully?(hdr) } rescue nil) && hdr[0, 4] == "CBT1".to_slice
              cur_w = IO::ByteFormat::LittleEndian.decode(UInt16, hdr[4, 2]).to_i
              cur_h = IO::ByteFormat::LittleEndian.decode(UInt16, hdr[6, 2]).to_i
              dim_mismatch = (cur_w != width || cur_h != height)
            end
          end
          is_stale = !File.exists?(out_full) || dim_mismatch || (File.info(full_src).modification_time > File.info(out_full).modification_time)
          if is_stale
            begin
              Importers::FluoriteMedia.convert_texture(
                full_src,
                out_full,
                Importers::FluoriteMedia::TextureConfig.new(width: width, height: height, clut_bits: clut)
              )
            rescue
            end
          end
        end
      end

      asset = Citrine::ISO::DiscManifest.current.add_texture(
        File.exists?(out_full) ? out_full : full_src,
        out_target,
        width: width,
        height: height,
        clut: clut
      )
      Crystal::StringLiteral.new(asset.target_name)
    end

    private def expand_bake_mesh(call : Crystal::Call) : Crystal::ASTNode
      expand_bake_model(call)
    end

    private def expand_bake_model(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      arg0 = call.args[0]
      src_rel = arg0.is_a?(Crystal::StringLiteral) ? arg0.value : arg0.to_s
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil
      tex_size = (call.args.size > 2 && call.args[2].is_a?(Crystal::NumberLiteral)) ? call.args[2].as(Crystal::NumberLiteral).value.to_i : 128

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_target = target_rel || File.basename(src_rel).sub(/\.(glb|gltf|obj|fbx|dae|stl)$/i, ".cbm")
      out_full = File.join(base_dir, out_target)
      out_dir = File.dirname(out_full)
      out_rel_dir = File.dirname(out_target)
      rel_prefix = (out_rel_dir == "." || out_rel_dir.empty?) ? "" : out_rel_dir.gsub('\\', '/')

      if File.exists?(full_src)
        ext = File.extname(full_src).downcase
        if Tools::ModelImporter.supported_extension?(ext)
          is_stale = !File.exists?(out_full) || (File.info(full_src).modification_time > File.info(out_full).modification_time)
          if is_stale
            begin
              _, emitted_cbts = Tools::ModelImporter.import_cbm(
                full_src,
                out_full,
                texture_out_dir: out_dir,
                texture_rel_prefix: rel_prefix,
                max_tex_dim: tex_size
              )
              emitted_cbts.each do |cbt_abs|
                cbt_disc = rel_prefix.empty? ? File.basename(cbt_abs) : "#{rel_prefix}/#{File.basename(cbt_abs)}"
                Citrine::ISO::DiscManifest.current.add_file(cbt_abs, cbt_disc)
              end
            rescue
            end
          elsif File.exists?(out_full)
            # Re-register referenced .cbt material textures from cached CBM2 on warm builds
            begin
              cached_mdl = Importers::MeshImporter.import_cbm(File.read(out_full).to_slice)
              cached_mdl.materials.each do |mat|
                next if mat.texture_path.empty?
                cbt_abs = File.expand_path(mat.texture_path, base_dir)
                cbt_abs = File.join(out_dir, File.basename(mat.texture_path)) unless File.file?(cbt_abs)
                if File.file?(cbt_abs)
                  Citrine::ISO::DiscManifest.current.add_file(cbt_abs, mat.texture_path)
                end
              end
            rescue
            end
          end
        end
      end

      asset = Citrine::ISO::DiscManifest.current.add_file(
        File.exists?(out_full) ? out_full : full_src,
        out_target
      )
      Crystal::StringLiteral.new(asset.target_name)
    end

    private def expand_bake_cd_track(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::NumberLiteral.new(0) if call.args.empty?
      arg0 = call.args[0]
      src_rel = arg0.is_a?(Crystal::StringLiteral) ? arg0.value : arg0.to_s
      track_num = (call.args.size > 1 && call.args[1].is_a?(Crystal::NumberLiteral)) ? call.args[1].as(Crystal::NumberLiteral).value.to_i : nil

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      ext = File.extname(full_src).downcase
      final_track_path = full_src
      if [".wav", ".mp3", ".ogg", ".flac"].includes?(ext)
        out_raw_name = sprintf("track%02d.raw", track_num || Citrine::ISO::DiscManifest.current.next_cd_track_number)
        out_raw_path = File.join(base_dir, out_raw_name)
        if !File.exists?(out_raw_path) || (File.info(full_src).modification_time > File.info(out_raw_path).modification_time)
          begin
            Citrine::Importers::FluoriteMedia.convert_cdda(full_src, out_raw_path)
          rescue
          end
        end
        final_track_path = out_raw_path if File.exists?(out_raw_path)
      end

      asset = Citrine::ISO::DiscManifest.current.add_cd_track(final_track_path, track_num)
      Crystal::NumberLiteral.new(asset.track_number || 2)
    end

    private def expand_bake_stream(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      arg0 = call.args[0]
      src_rel = arg0.is_a?(Crystal::StringLiteral) ? arg0.value : arg0.to_s
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil

      bitrate = 96_000
      call.named_args.try(&.each do |narg|
        if narg.name == "bitrate"
          if narg.value.is_a?(Crystal::NumberLiteral)
            bitrate = narg.value.as(Crystal::NumberLiteral).value.to_i
          elsif narg.value.is_a?(Crystal::Call) && narg.value.as(Crystal::Call).name == "kbps"
            obj = narg.value.as(Crystal::Call).obj
            if obj.is_a?(Crystal::NumberLiteral)
              bitrate = obj.as(Crystal::NumberLiteral).value.to_i * 1000
            end
          end
        elsif narg.name == "quality"
          val = narg.value.to_s.sub(/^:/, "")
          case val
          when "hi", "high", "studio"      then bitrate = 192_000
          when "mid", "medium", "standard" then bitrate = 96_000
          when "low", "compact"            then bitrate = 64_000
          when "voice", "speech"           then bitrate = 32_000
          end
        end
      end)

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_target = target_rel || File.basename(src_rel).sub(/\.(wav|ogg|mp3|flac|m4a|aac)$/i, ".cas")
      out_full = File.join(base_dir, out_target)

      if File.exists?(full_src) && (!File.exists?(out_full) || File.info(full_src).modification_time > File.info(out_full).modification_time)
        ext = File.extname(full_src).downcase
        if [".wav", ".ogg", ".mp3", ".flac", ".m4a", ".aac"].includes?(ext)
          begin
            Citrine::Importers::FluoriteMedia.convert_to_cas(full_src, out_full, bitrate: bitrate)
          rescue
          end
        end
      end

      asset = Citrine::ISO::DiscManifest.current.add_file(File.exists?(out_full) ? out_full : full_src, out_target)
      Crystal::StringLiteral.new(asset.target_name)
    end

    private def expand_bake_dvd_video(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      arg0 = call.args[0]
      src_rel = arg0.is_a?(Crystal::StringLiteral) ? arg0.value : arg0.to_s
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_target = target_rel || File.basename(src_rel).sub(/\.(mp4|avi|mov|mkv)$/i, ".pss")
      out_full = File.join(base_dir, out_target)

      if File.exists?(full_src) && (!File.exists?(out_full) || File.info(full_src).modification_time > File.info(out_full).modification_time)
        ext = File.extname(full_src).downcase
        if [".mp4", ".avi", ".mov", ".mkv", ".webm"].includes?(ext)
          begin
            Citrine::Importers::FluoriteMedia.convert_video(full_src, out_full, Citrine::Importers::FluoriteMedia::VideoConfig.new(fps: 15))
          rescue
          end
        end
      end

      asset = Citrine::ISO::DiscManifest.current.add_dvd_video(File.exists?(out_full) ? out_full : full_src, out_target)
      Crystal::StringLiteral.new(asset.target_name)
    end

    private def expand_bake_spu2_sound(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      arg0 = call.args[0]
      src_rel = arg0.is_a?(Crystal::StringLiteral) ? arg0.value : arg0.to_s
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_target = target_rel || File.basename(src_rel).sub(/\.(wav|ogg|mp3|flac)$/i, ".vag")
      out_full = File.join(base_dir, out_target)

      if File.exists?(full_src) && (!File.exists?(out_full) || File.info(full_src).modification_time > File.info(out_full).modification_time)
        ext = File.extname(full_src).downcase
        if [".wav", ".ogg", ".mp3", ".flac"].includes?(ext)
          begin
            Citrine::Importers::FluoriteMedia.convert_audio(full_src, out_full, Citrine::Importers::FluoriteMedia::AudioConfig.new(sample_rate: 22050))
          rescue
          end
        end
      end

      asset = Citrine::ISO::DiscManifest.current.add_spu2_sound(File.exists?(out_full) ? out_full : full_src, out_target)
      Crystal::StringLiteral.new(asset.target_name)
    end

    private def expand_disc_files(call : Crystal::Call) : Crystal::ASTNode
      elems = [] of Crystal::ASTNode
      Citrine::ISO::DiscManifest.current.data_files.each do |a|
        elems << Crystal::StringLiteral.new(a.target_name)
      end
      Crystal::ArrayLiteral.new(elems)
    end

    private def extract_macro_str(node : Crystal::ASTNode) : String
      case node
      when Crystal::StringLiteral then node.value
      when Crystal::SymbolLiteral then node.value
      when Crystal::Var           then node.name
      else                             node.to_s.gsub(/^:/, "").gsub(/^"|"$/, "")
      end
    end

    private def expand_zone_id(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::NumberLiteral.new(0) if call.args.empty?
      zname = extract_macro_str(call.args[0])
      zid = Citrine::ISO::DiscManifest.current.zone_id_for(zname)
      Crystal::NumberLiteral.new(zid.to_i32)
    end

    # Declarative physical disc LBA layout DSL:
    # Citrine.disc_layout do
    #   pack_by_default true
    #   zone :downtown, pack: "DOWNTOWN.PAK" do
    #     place "assets/downtown/**"
    #     replicate "assets/shared/**"
    #     side_by_side "DOWNTOWN.PAK", "assets/music/downtown.cas"
    #   end
    #   loose "assets/config/**"
    # end
    private def expand_disc_layout(call : Crystal::Call) : Crystal::ASTNode
      manifest = Citrine::ISO::DiscManifest.current
      emitted_calls = [] of Crystal::ASTNode
      if blk = call.block
        stmts = blk.body.is_a?(Crystal::Expressions) ? blk.body.as(Crystal::Expressions).expressions : [blk.body]
        stmts.each do |stmt|
          next unless stmt.is_a?(Crystal::Call)
          case stmt.name
          when "media"
            if a0 = stmt.args.first?
              mstr = extract_macro_str(a0).downcase
              manifest.media_type = (mstr == "cd" || mstr == "cdrom") ? :cd : :dvd
            end
          when "contiguous_zones!", "contiguous_zones"
            if a0 = stmt.args.first?
              manifest.require_contiguous_zones = (a0.to_s != "false")
            else
              manifest.require_contiguous_zones = true
            end
          when "pack_by_default"
            if a0 = stmt.args.first?
              manifest.pack_by_default = (a0.to_s != "false")
            end
          when "default_pack"
            if a0 = stmt.args.first?
              manifest.default_pack_name = extract_macro_str(a0)
            end
          when "loose"
            stmt.args.each { |a| manifest.add_loose_pattern(extract_macro_str(a)) }
          when "side_by_side"
            manifest.add_side_by_side(stmt.args.map { |a| extract_macro_str(a) })
          when "replicate", "duplicate"
            next if stmt.args.empty?
            pat = extract_macro_str(stmt.args[0])
            stmt.named_args.try(&.each do |na|
              if (na.name == "across" || na.name == "zones") && na.value.is_a?(Crystal::ArrayLiteral)
                na.value.as(Crystal::ArrayLiteral).elements.each do |el|
                  zn = extract_macro_str(el)
                  zspec = manifest.ensure_zone(zn)
                  zspec.replicate_patterns << pat unless zspec.replicate_patterns.includes?(pat)
                end
              end
            end)
          when "rooms"
            next if stmt.args.empty?
            glob_rel = extract_macro_str(stmt.args[0])
            assets_dir = "assets/rooms"
            pack_prefix = "R"
            ovl_dir = "ovl"
            start_id = 1
            stmt.named_args.try(&.each do |na|
              case na.name
              when "assets_dir"  then assets_dir = extract_macro_str(na.value).gsub('\\', '/').rstrip('/')
              when "pack_prefix" then pack_prefix = extract_macro_str(na.value)
              when "ovl_dir"     then ovl_dir = extract_macro_str(na.value).gsub('\\', '/').strip('/')
              when "start_id"    then start_id = na.value.to_s.to_i? || 1
              end
            end)
            base_dir = @filename ? File.dirname(@filename.not_nil!) : Dir.current
            abs_glob = File.expand_path(glob_rel, base_dir).gsub('\\', '/')
            matched_files = Dir.glob(abs_glob).select { |p| File.file?(p) }.sort!
            matched_files.each_with_index do |full_src, idx|
              norm_src = full_src.gsub('\\', '/')
              stem = File.basename(norm_src, ".cr")
              short_tag = stem.includes?("_") ? stem.split("_").first : stem
              pack_name = sprintf("%s%02d.PAK", pack_prefix, idx)
              oid = start_id + idx
              clean_ov_tgt = "#{ovl_dir}/#{short_tag}.ovl"
              zspec = manifest.ensure_zone(stem, pack_name)
              zspec.contiguous = true
              manifest.add_overlay(oid, clean_ov_tgt, norm_src)
              zspec.overlay_target = clean_ov_tgt
              zspec.place_patterns << "#{assets_dir}/#{stem}/**"
              zspec.stream_patterns << "#{assets_dir}/#{stem}/*.cas"
              emitted_calls << Crystal::Call.new(
                Crystal::Path.new(["Citrine"]),
                "register_overlay",
                [
                  Crystal::NumberLiteral.new(oid),
                  Crystal::StringLiteral.new(clean_ov_tgt),
                  Crystal::StringLiteral.new(norm_src),
                ] of Crystal::ASTNode
              )
            end
          when "zone", "room"
            next if stmt.args.empty?
            zname = extract_macro_str(stmt.args[0])
            pack_name : String? = nil
            is_contig = (stmt.name == "room") || manifest.require_contiguous_zones
            if stmt.args.size > 1 && stmt.args[1].is_a?(Crystal::StringLiteral)
              pack_name = stmt.args[1].as(Crystal::StringLiteral).value
            end
            stmt.named_args.try(&.each do |na|
              if na.name == "pack"
                pack_name = extract_macro_str(na.value)
              elsif na.name == "contiguous"
                is_contig = (na.value.to_s != "false")
              end
            end)
            zspec = manifest.ensure_zone(zname, pack_name)
            zspec.contiguous = true if is_contig
            if zblk = stmt.block
              zstmts = zblk.body.is_a?(Crystal::Expressions) ? zblk.body.as(Crystal::Expressions).expressions : [zblk.body]
              zstmts.each do |zs|
                next unless zs.is_a?(Crystal::Call)
                case zs.name
                when "contiguous!", "contiguous"
                  zspec.contiguous = zs.args.empty? ? true : (zs.args[0].to_s != "false")
                when "overlay"
                  if zs.args.size >= 2
                    oid = zs.args[0].to_s.to_i? || zspec.zone_id.to_i
                    src_rel = extract_macro_str(zs.args[1])
                    tgt_rel = if zs.args.size >= 3
                                extract_macro_str(zs.args[2])
                              else
                                named_tgt : String? = nil
                                zs.named_args.try(&.each do |na|
                                  named_tgt = extract_macro_str(na.value) if na.name == "target"
                                end)
                                named_tgt || "ovl/#{zspec.name}.ovl"
                              end
                    full_ov_src = resolve_asset_path(src_rel).gsub('\\', '/')
                    clean_ov_tgt = tgt_rel.gsub('\\', '/').lstrip('/')
                    manifest.add_overlay(oid, clean_ov_tgt, full_ov_src)
                    zspec.overlay_target = clean_ov_tgt
                    zspec.contiguous = true
                    emitted_calls << Crystal::Call.new(
                      Crystal::Path.new(["Citrine"]),
                      "register_overlay",
                      [
                        Crystal::NumberLiteral.new(oid),
                        Crystal::StringLiteral.new(clean_ov_tgt),
                        Crystal::StringLiteral.new(full_ov_src),
                      ] of Crystal::ASTNode
                    )
                  elsif zs.args.size == 1
                    zspec.overlay_target = extract_macro_str(zs.args[0]).gsub('\\', '/').lstrip('/')
                    zspec.contiguous = true
                  end
                when "place", "include_files"
                  zs.args.each { |a| zspec.place_patterns << extract_macro_str(a) }
                when "replicate", "duplicate"
                  zs.args.each { |a| zspec.replicate_patterns << extract_macro_str(a) }
                when "side_by_side"
                  zs.args.each { |a| zspec.side_by_side_items << extract_macro_str(a) }
                when "stream"
                  if zspec.contiguous
                    zs.args.each { |a| zspec.stream_patterns << extract_macro_str(a) }
                  else
                    p_label = zspec.pack_name || "#{zspec.name.upcase}.PAK"
                    zspec.side_by_side_items << p_label unless zspec.side_by_side_items.includes?(p_label)
                    zs.args.each { |a| zspec.side_by_side_items << extract_macro_str(a) }
                  end
                end
              end
            end
          end
        end
      end
      emitted_calls << Crystal::NilLiteral.new
      Crystal::Expressions.new(emitted_calls)
    end

    # Declarative COV1 dynamic code overlay entrypoint generator:
    #   Citrine.export_overlay(MyRoomScene)
    #   Citrine.export_overlay(MyRoomScene, MySharedState)
    private def expand_export_overlay(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::Nop.new if call.args.empty?
      scene_type = call.args[0].to_s.strip
      state_type = call.args.size >= 2 ? call.args[1].to_s.strip : nil

      code = if st = state_type
               <<-CR
               module CitrineOverlayExportHost
                 @@scene : #{scene_type}? = nil

                 def self.init(state : #{st}) : Int32
                   sc = #{scene_type}.new(state)
                   sc.enter
                   @@scene = sc
                   1
                 end

                 def self.step : Int32
                   if sc = @@scene
                     sc.update(Citrine.get_delta_time)
                   end
                   1
                 end

                 def self.draw : Int32
                   if sc = @@scene
                     sc.draw
                   end
                   1
                 end

                 def self.shutdown : Int32
                   if sc = @@scene
                     sc.exit
                   end
                   @@scene = nil
                   1
                 end
               end

               def __ovl_init(state : #{st}) : Int32
                 CitrineOverlayExportHost.init(state)
               end

               def __ovl_step : Int32
                 CitrineOverlayExportHost.step
               end

               def __ovl_draw : Int32
                 CitrineOverlayExportHost.draw
               end

               def __ovl_shutdown : Int32
                 CitrineOverlayExportHost.shutdown
               end
               CR
             else
               <<-CR
               module CitrineOverlayExportHost
                 @@scene : #{scene_type}? = nil

                 def self.init(seed : UInt32) : Int32
                   _ = seed
                   sc = #{scene_type}.new
                   sc.enter
                   @@scene = sc
                   1
                 end

                 def self.step : Int32
                   if sc = @@scene
                     sc.update(Citrine.get_delta_time)
                   end
                   1
                 end

                 def self.draw : Int32
                   if sc = @@scene
                     sc.draw
                   end
                   1
                 end

                 def self.shutdown : Int32
                   if sc = @@scene
                     sc.exit
                   end
                   @@scene = nil
                   1
                 end
               end

               def __ovl_init(seed : UInt32) : Int32
                 CitrineOverlayExportHost.init(seed)
               end

               def __ovl_step : Int32
                 CitrineOverlayExportHost.step
               end

               def __ovl_draw : Int32
                 CitrineOverlayExportHost.draw
               end

               def __ovl_shutdown : Int32
                 CitrineOverlayExportHost.shutdown
               end
               CR
             end

      parse_macro_generated_code(code, "Citrine.export_overlay", call)
    end

    # Rewrites references/assignments to `overlay do ... end` hoisted state variables and helper defs
    # onto a hygienic `.ovl_bss` module (`CitrineOverlayDslHost_<id>`).
    private class OverlayStateRewriter < Crystal::Transformer
      def initialize(
        @host_mod_name : String,
        @state_vars : Set(String),
        @helper_defs : Set(String),
        shadowed : Set(String) = Set(String).new,
        @in_hook_body : Bool = true,
      )
        @shadowed = shadowed.dup
      end

      def transform(node : Crystal::Var) : Crystal::ASTNode
        if @state_vars.includes?(node.name) && !@shadowed.includes?(node.name)
          Crystal::ClassVar.new("@@#{node.name}")
        else
          node
        end
      end

      def transform(node : Crystal::InstanceVar) : Crystal::ASTNode
        clean = node.name.lstrip('@')
        if @state_vars.includes?(clean)
          Crystal::ClassVar.new("@@#{clean}")
        else
          node
        end
      end

      def transform(node : Crystal::Call) : Crystal::ASTNode
        has_named = !(node.named_args.nil? || node.named_args.not_nil!.empty?)
        if (node.obj.nil? || node.obj.is_a?(Crystal::Self)) && node.args.empty? && node.block.nil? && node.block_arg.nil? && !has_named &&
           @state_vars.includes?(node.name) && (node.obj.is_a?(Crystal::Self) || !@shadowed.includes?(node.name))
          return Crystal::ClassVar.new("@@#{node.name}")
        end
        if node.obj.is_a?(Crystal::Self) && node.name.ends_with?("=") && node.args.size == 1 && node.block.nil? && !has_named
          base_n = node.name[0...-1]
          if @state_vars.includes?(base_n)
            rhs = node.args[0].transform(self)
            return Crystal::Assign.new(Crystal::ClassVar.new("@@#{base_n}"), rhs)
          end
        end

        if obj = node.obj
          node.obj = obj.transform(self)
        end
        node.args = node.args.map { |a| a.transform(self).as(Crystal::ASTNode) }
        node.named_args.try(&.each { |na| na.value = na.value.transform(self) })
        if ba = node.block_arg
          node.block_arg = ba.transform(self)
        end
        if blk = node.block
          node.block = blk.transform(self).as(Crystal::Block)
        end

        if node.obj.nil? && @helper_defs.includes?(node.name) && !@shadowed.includes?(node.name)
          node.obj = Crystal::Path.new([@host_mod_name])
        end
        node
      end

      def transform(node : Crystal::Block) : Crystal::ASTNode
        old_sh = @shadowed.dup
        node.args.each { |a| @shadowed << a.name unless a.name.empty? }
        node.body = node.body.transform(self)
        @shadowed = old_sh
        node
      end

      def transform(node : Crystal::ProcLiteral) : Crystal::ASTNode
        old_sh = @shadowed.dup
        old_hk = @in_hook_body
        @in_hook_body = false
        node.def.args.each { |a| @shadowed << a.name unless a.name.empty? }
        if b = node.def.body
          node.def.body = b.transform(self)
        end
        @shadowed = old_sh
        @in_hook_body = old_hk
        node
      end

      def transform(node : Crystal::Return) : Crystal::ASTNode
        node = super.as(Crystal::Return)
        if @in_hook_body && node.exp.nil?
          Crystal::Return.new(Crystal::NumberLiteral.new(1))
        else
          node
        end
      end

      def transform(node : Crystal::ClassDef) : Crystal::ASTNode
        node
      end

      def transform(node : Crystal::ModuleDef) : Crystal::ASTNode
        node
      end
    end

    private def collect_overlay_ivars(node : Crystal::ASTNode?, out_names : Set(String)) : Nil
      return unless node
      case node
      when Crystal::InstanceVar
        clean = node.name.lstrip('@')
        out_names << clean unless clean.empty?
      when Crystal::ClassDef, Crystal::ModuleDef
        # Do not steal @ivars belonging to nested classes/structs/modules
      when Crystal::Expressions
        node.expressions.each { |e| collect_overlay_ivars(e, out_names) }
      when Crystal::Assign
        collect_overlay_ivars(node.target, out_names)
        collect_overlay_ivars(node.value, out_names)
      when Crystal::OpAssign
        collect_overlay_ivars(node.target, out_names)
        collect_overlay_ivars(node.value, out_names)
      when Crystal::TypeDeclaration
        collect_overlay_ivars(node.var, out_names)
        collect_overlay_ivars(node.value, out_names)
      when Crystal::If
        collect_overlay_ivars(node.cond, out_names)
        collect_overlay_ivars(node.then, out_names)
        collect_overlay_ivars(node.else, out_names)
      when Crystal::Unless
        collect_overlay_ivars(node.cond, out_names)
        collect_overlay_ivars(node.then, out_names)
        collect_overlay_ivars(node.else, out_names)
      when Crystal::While
        collect_overlay_ivars(node.cond, out_names)
        collect_overlay_ivars(node.body, out_names)
      when Crystal::Until
        collect_overlay_ivars(node.cond, out_names)
        collect_overlay_ivars(node.body, out_names)
      when Crystal::Call
        collect_overlay_ivars(node.obj, out_names)
        node.args.each { |a| collect_overlay_ivars(a, out_names) }
        node.named_args.try(&.each { |na| collect_overlay_ivars(na.value, out_names) })
        if blk = node.block
          collect_overlay_ivars(blk.body, out_names)
        end
      when Crystal::And, Crystal::Or
        collect_overlay_ivars(node.left, out_names)
        collect_overlay_ivars(node.right, out_names)
      when Crystal::Not
        collect_overlay_ivars(node.exp, out_names)
      when Crystal::StringInterpolation
        node.expressions.each { |e| collect_overlay_ivars(e, out_names) }
      when Crystal::Def
        collect_overlay_ivars(node.body, out_names)
      when Crystal::Case
        collect_overlay_ivars(node.cond, out_names)
        node.whens.each { |w| collect_overlay_ivars(w.body, out_names) }
        collect_overlay_ivars(node.else, out_names)
      when Crystal::ExceptionHandler
        collect_overlay_ivars(node.body, out_names)
        node.rescues.try(&.each { |r| collect_overlay_ivars(r.body, out_names) })
        collect_overlay_ivars(node.else, out_names)
        collect_overlay_ivars(node.ensure, out_names)
      end
      nil
    end

    # Declarative block-based COV1 dynamic code overlay lifecycle DSL:
    #
    #   overlay do
    #     world : MyWorld? = nil
    #     init { |seed| world = MyWorld.new(seed) }
    #     step { world.try(&.step_frame) }
    #     draw { world.try(&.draw) }
    #     shutdown { world.try(&.free); world = nil }
    #   end
    private def expand_overlay_dsl(call : Crystal::Call) : Crystal::ASTNode
      blk = call.block
      peeled_state_arg : String? = nil
      if blk.nil? && call.args.size == 1 && (ic = call.args[0]).is_a?(Crystal::Call) && (iblk = ic.block)
        blk = iblk
        peeled_state_arg = ic.obj ? "#{ic.obj}::#{ic.name}" : ic.name
      end
      return call unless blk

      @@hygiene_counter += 1
      host_mod_name = "CitrineOverlayDslHost_#{@@hygiene_counter}"
      state_type_str = if psa = peeled_state_arg
                         (psa.empty? || psa == "nil" || psa == "Nil") ? nil : psa
                       elsif !call.args.empty?
                         st = call.args[0].to_s.strip
                         (st.empty? || st == "nil" || st == "Nil") ? nil : st
                       else
                         nil
                       end
      init_abi_type_str = state_type_str || "UInt32"
      init_type_node = Crystal::Parser.parse(init_abi_type_str)

      raw_body = blk.body
      stmts = raw_body.is_a?(Crystal::Expressions) ? raw_body.expressions : [raw_body]

      state_vars = Set(String).new
      helper_defs = Set(String).new
      hoisted_types = [] of Crystal::ASTNode
      mod_decls = [] of Crystal::ASTNode
      extra_init_stmts = [] of Crystal::ASTNode
      raw_helpers = [] of Crystal::Def
      init_blocks = [] of Crystal::Block
      step_blocks = [] of Crystal::Block
      draw_blocks = [] of Crystal::Block
      shutdown_blocks = [] of Crystal::Block

      stmts.each do |stmt|
        if stmt.is_a?(Crystal::Call) && stmt.obj.nil? && (hblk = stmt.block) &&
           ["init", "enter", "step", "update", "draw", "render", "shutdown", "unload", "exit"].includes?(stmt.name)
          case stmt.name
          when "init", "enter"
            init_blocks << hblk
          when "step", "update"
            step_blocks << hblk
          when "draw", "render"
            draw_blocks << hblk
          when "shutdown", "unload", "exit"
            shutdown_blocks << hblk
          end
        elsif stmt.is_a?(Crystal::TypeDeclaration)
          vname = stmt.var.to_s.lstrip('@')
          state_vars << vname
          t_str = stmt.declared_type.to_s
          def_val = if dv = stmt.value
                      dv.clone
                    elsif t_str.ends_with?("?") || t_str.includes?("Nil")
                      Crystal::NilLiteral.new
                    else
                      nil
                    end
          mod_decls << Crystal::TypeDeclaration.new(
            Crystal::ClassVar.new("@@#{vname}"),
            stmt.declared_type.clone,
            def_val
          )
        elsif stmt.is_a?(Crystal::Assign)
          if stmt.target.is_a?(Crystal::Var) || stmt.target.is_a?(Crystal::InstanceVar) || stmt.target.is_a?(Crystal::ClassVar)
            vname = stmt.target.to_s.lstrip('@')
            state_vars << vname
            mod_decls << Crystal::Assign.new(Crystal::ClassVar.new("@@#{vname}"), stmt.value.clone)
          else
            mod_decls << stmt.clone
          end
        elsif stmt.is_a?(Crystal::Def)
          helper_defs << stmt.name if stmt.receiver.nil?
          raw_helpers << stmt
        elsif stmt.is_a?(Crystal::ClassDef) || stmt.is_a?(Crystal::ModuleDef) ||
              stmt.is_a?(Crystal::EnumDef) || stmt.is_a?(Crystal::Alias)
          hoisted_types << stmt.clone
        elsif !stmt.is_a?(Crystal::Nop)
          extra_init_stmts << stmt
        end
      end

      discovered_ivars = Set(String).new
      init_blocks.each { |b| collect_overlay_ivars(b.body, discovered_ivars) }
      step_blocks.each { |b| collect_overlay_ivars(b.body, discovered_ivars) }
      draw_blocks.each { |b| collect_overlay_ivars(b.body, discovered_ivars) }
      shutdown_blocks.each { |b| collect_overlay_ivars(b.body, discovered_ivars) }
      raw_helpers.each { |h| collect_overlay_ivars(h.body, discovered_ivars) }
      extra_init_stmts.each { |s| collect_overlay_ivars(s, discovered_ivars) }

      discovered_ivars.each do |iv|
        unless state_vars.includes?(iv)
          state_vars << iv
          mod_decls << Crystal::Assign.new(Crystal::ClassVar.new("@@#{iv}"), Crystal::NilLiteral.new)
        end
      end

      mod_body_nodes = [] of Crystal::ASTNode
      mod_body_nodes.concat(mod_decls)

      raw_helpers.each do |hdef|
        sh = Set(String).new
        hdef.args.each { |a| sh << a.name.lstrip('@') unless a.name.empty? }
        rewriter = OverlayStateRewriter.new(host_mod_name, state_vars, helper_defs, sh, in_hook_body: false)
        new_body = hdef.body.clone.transform(rewriter)
        mod_body_nodes << Crystal::Def.new(
          hdef.name,
          hdef.args.map(&.clone),
          new_body,
          receiver: hdef.receiver ? hdef.receiver.not_nil!.clone : Crystal::Self.new,
          block_arg: hdef.block_arg.try(&.clone),
          return_type: hdef.return_type.try(&.clone)
        )
      end

      # 1. self.init(__ovl_init_arg : UInt32 | StateType) : Int32
      init_exprs = [] of Crystal::ASTNode
      init_exprs << Crystal::Assign.new(Crystal::Underscore.new, Crystal::Var.new("__ovl_init_arg"))
      unless extra_init_stmts.empty?
        rw_extra = OverlayStateRewriter.new(host_mod_name, state_vars, helper_defs)
        extra_init_stmts.each { |es| init_exprs << es.clone.transform(rw_extra) }
      end
      init_blocks.each do |ib|
        sh = Set(String).new
        if (a0 = ib.args.first?) && !a0.name.empty?
          sh << a0.name
          init_exprs << Crystal::Assign.new(Crystal::Var.new(a0.name), Crystal::Var.new("__ovl_init_arg"))
        end
        rw = OverlayStateRewriter.new(host_mod_name, state_vars, helper_defs, sh)
        init_exprs << ib.body.clone.transform(rw) unless ib.body.is_a?(Crystal::Nop)
      end
      init_exprs << Crystal::NumberLiteral.new(1)
      mod_body_nodes << Crystal::Def.new(
        "init",
        [Crystal::Arg.new("__ovl_init_arg", restriction: init_type_node.clone)],
        Crystal::Expressions.new(init_exprs),
        receiver: Crystal::Self.new,
        return_type: Crystal::Path.new(["Int32"])
      )

      # 2. self.step : Int32
      step_exprs = [] of Crystal::ASTNode
      step_blocks.each do |sb|
        sh = Set(String).new
        if (a0 = sb.args.first?) && !a0.name.empty?
          sh << a0.name
          step_exprs << Crystal::Assign.new(
            Crystal::Var.new(a0.name),
            Crystal::Call.new(Crystal::Path.new(["Citrine"]), "delta_time")
          )
        end
        rw = OverlayStateRewriter.new(host_mod_name, state_vars, helper_defs, sh)
        step_exprs << sb.body.clone.transform(rw) unless sb.body.is_a?(Crystal::Nop)
      end
      step_exprs << Crystal::NumberLiteral.new(1)
      mod_body_nodes << Crystal::Def.new(
        "step",
        [] of Crystal::Arg,
        Crystal::Expressions.new(step_exprs),
        receiver: Crystal::Self.new,
        return_type: Crystal::Path.new(["Int32"])
      )

      # 3. self.draw : Int32
      draw_exprs = [] of Crystal::ASTNode
      draw_blocks.each do |db|
        rw = OverlayStateRewriter.new(host_mod_name, state_vars, helper_defs)
        draw_exprs << db.body.clone.transform(rw) unless db.body.is_a?(Crystal::Nop)
      end
      draw_exprs << Crystal::NumberLiteral.new(1)
      mod_body_nodes << Crystal::Def.new(
        "draw",
        [] of Crystal::Arg,
        Crystal::Expressions.new(draw_exprs),
        receiver: Crystal::Self.new,
        return_type: Crystal::Path.new(["Int32"])
      )

      # 4. self.shutdown : Int32
      shutdown_exprs = [] of Crystal::ASTNode
      shutdown_blocks.each do |xb|
        rw = OverlayStateRewriter.new(host_mod_name, state_vars, helper_defs)
        shutdown_exprs << xb.body.clone.transform(rw) unless xb.body.is_a?(Crystal::Nop)
      end
      shutdown_exprs << Crystal::NumberLiteral.new(1)
      mod_body_nodes << Crystal::Def.new(
        "shutdown",
        [] of Crystal::Arg,
        Crystal::Expressions.new(shutdown_exprs),
        receiver: Crystal::Self.new,
        return_type: Crystal::Path.new(["Int32"])
      )

      host_mod_def = Crystal::ModuleDef.new(
        Crystal::Path.new([host_mod_name]),
        Crystal::Expressions.new(mod_body_nodes)
      )

      host_path = Crystal::Path.new([host_mod_name])
      ovl_init = Crystal::Def.new(
        "__ovl_init",
        [Crystal::Arg.new("__ovl_arg", restriction: init_type_node.clone)],
        Crystal::Call.new(host_path.clone, "init", [Crystal::Var.new("__ovl_arg").as(Crystal::ASTNode)]),
        return_type: Crystal::Path.new(["Int32"])
      )
      ovl_step = Crystal::Def.new(
        "__ovl_step",
        [] of Crystal::Arg,
        Crystal::Call.new(host_path.clone, "step"),
        return_type: Crystal::Path.new(["Int32"])
      )
      ovl_draw = Crystal::Def.new(
        "__ovl_draw",
        [] of Crystal::Arg,
        Crystal::Call.new(host_path.clone, "draw"),
        return_type: Crystal::Path.new(["Int32"])
      )
      ovl_shutdown = Crystal::Def.new(
        "__ovl_shutdown",
        [] of Crystal::Arg,
        Crystal::Call.new(host_path.clone, "shutdown"),
        return_type: Crystal::Path.new(["Int32"])
      )

      out_nodes = [] of Crystal::ASTNode
      out_nodes.concat(hoisted_types)
      out_nodes << host_mod_def
      out_nodes << ovl_init
      out_nodes << ovl_step
      out_nodes << ovl_draw
      out_nodes << ovl_shutdown
      Crystal::Expressions.new(out_nodes)
    end

    # Declarative host COV1 overlay table registration DSL:
    #
    #   overlays do
    #     mount "../18_win95_3d_pipes/overlay.cr", as: "OVL/EX04.OVL"
    #   end
    private def expand_overlays_dsl(call : Crystal::Call) : Crystal::ASTNode
      blk = call.block
      return call unless blk

      next_id = 1
      call.named_args.try(&.each do |na|
        if na.name == "start_id"
          next_id = na.value.to_s.to_i? || 1
        end
      end)

      stmts = blk.body.is_a?(Crystal::Expressions) ? blk.body.as(Crystal::Expressions).expressions : [blk.body]
      emitted = [] of Crystal::ASTNode

      stmts.each do |stmt|
        next unless stmt.is_a?(Crystal::Call)
        next unless stmt.name == "mount" || stmt.name == "overlay" || stmt.name == "register"
        next if stmt.args.empty?

        src_rel = extract_macro_str(stmt.args[0])
        tgt_rel : String? = stmt.args.size >= 2 ? extract_macro_str(stmt.args[1]) : nil
        explicit_id : Int32? = nil

        stmt.named_args.try(&.each do |na|
          case na.name
          when "as", "target", "disc_path"
            tgt_rel = extract_macro_str(na.value)
          when "id"
            explicit_id = na.value.to_s.to_i?
          end
        end)

        oid = explicit_id || next_id
        next_id = oid + 1

        clean_tgt = if tr = tgt_rel
                      tr.gsub('\\', '/').lstrip('/')
                    else
                      norm = src_rel.gsub('\\', '/')
                      base_stem = File.basename(norm, ".cr")
                      stem = if base_stem.downcase == "overlay"
                               parent = File.basename(File.dirname(norm))
                               (parent == "." || parent.empty?) ? sprintf("OVL%02d", oid) : parent
                             else
                               base_stem
                             end
                      "OVL/#{stem.upcase.gsub(/[^A-Z0-9_]/, "_")[0, 8]}.OVL"
                    end

        emitted << Crystal::Call.new(
          Crystal::Path.new(["Citrine"]),
          "register_overlay",
          [
            Crystal::NumberLiteral.new(oid),
            Crystal::StringLiteral.new(clean_tgt),
            Crystal::StringLiteral.new(src_rel),
          ] of Crystal::ASTNode
        )
      end

      emitted << Crystal::NilLiteral.new if emitted.empty?
      Crystal::Expressions.new(emitted)
    end

    # Generates a typed zero-overhead hardware C-ABI descriptor wrapper around a 16B-aligned `Pointer(UInt32)`:
    #
    #   native_descriptor! ParticleDescriptor3D, words: 12 do
    #     i32 :active_count, slot: 0
    #     ptr :px, Float32, slot: 1
    #     f32 :attractor_x, slot: 10
    #   end
    private def expand_native_descriptor(call : Crystal::Call) : Crystal::ASTNode
      blk = call.block
      return call if call.args.empty? || blk.nil?

      type_name = call.args[0].to_s.strip
      words = 8
      if call.args.size >= 2
        words = call.args[1].to_s.to_i? || 8
      end
      call.named_args.try(&.each do |na|
        if na.name == "words" || na.name == "size"
          words = na.value.to_s.to_i? || words
        end
      end)
      words = 1 if words < 1

      stmts = blk.body.is_a?(Crystal::Expressions) ? blk.body.as(Crystal::Expressions).expressions : [blk.body]
      next_slot = 0

      code = String.build do |io|
        io << "class " << type_name << "\n"
        io << "  WORDS = " << words << "\n"
        io << "  getter raw : Pointer(UInt32)\n"
        io << "  @freed : Bool\n\n"
        io << "  def initialize\n"
        io << "    @raw = Pointer(UInt32).malloc(" << words << ", 0_u32)\n"
        io << "    @freed = false\n"
        io << "  end\n\n"
        io << "  def self.wrap(ptr : Pointer(UInt32)) : " << type_name << "\n"
        io << "    inst = " << type_name << ".new\n"
        io << "    inst.raw.free\n"
        io << "    inst.set_external_raw!(ptr)\n"
        io << "    inst\n"
        io << "  end\n\n"
        io << "  def set_external_raw!(ptr : Pointer(UInt32)) : Nil\n"
        io << "    @raw = ptr\n"
        io << "    @freed = true\n"
        io << "    nil\n"
        io << "  end\n\n"
        io << "  def [](idx : Int32) : UInt32\n"
        io << "    @raw[idx]\n"
        io << "  end\n\n"
        io << "  def []=(idx : Int32, val : UInt32 | Int32) : UInt32\n"
        io << "    u = val.to_u32!\n"
        io << "    @raw[idx] = u\n"
        io << "    u\n"
        io << "  end\n\n"
        io << "  def address : UInt64\n"
        io << "    @raw.address\n"
        io << "  end\n\n"
        io << "  def to_unsafe : Pointer(UInt32)\n"
        io << "    @raw\n"
        io << "  end\n\n"
        io << "  def free : Nil\n"
        io << "    return if @freed\n"
        io << "    @freed = true\n"
        io << "    @raw.free\n"
        io << "    nil\n"
        io << "  end\n"

        stmts.each do |stmt|
          if stmt.is_a?(Crystal::Call) && stmt.obj.nil? &&
             ["u32", "i32", "f32", "bool", "ptr", "flags"].includes?(stmt.name) && !stmt.args.empty?
            fname = extract_macro_str(stmt.args[0])
            slot_idx = next_slot
            stmt.named_args.try(&.each do |na|
              if na.name == "slot" || na.name == "at"
                slot_idx = na.value.to_s.to_i? || slot_idx
              end
            end)
            next_slot = slot_idx + 1

            case stmt.name
            when "u32"
              io << "\n  def " << fname << " : UInt32\n"
              io << "    @raw[" << slot_idx << "]\n"
              io << "  end\n"
              io << "  def " << fname << "=(val : UInt32 | Int32) : UInt32\n"
              io << "    u = val.to_u32!\n"
              io << "    @raw[" << slot_idx << "] = u\n"
              io << "    u\n"
              io << "  end\n"
            when "i32"
              io << "\n  def " << fname << " : Int32\n"
              io << "    @raw[" << slot_idx << "].to_i32!\n"
              io << "  end\n"
              io << "  def " << fname << "=(val : Int32 | UInt32) : Int32\n"
              io << "    @raw[" << slot_idx << "] = val.to_u32!\n"
              io << "    val.to_i32!\n"
              io << "  end\n"
            when "bool"
              io << "\n  def " << fname << " : Bool\n"
              io << "    @raw[" << slot_idx << "] != 0_u32\n"
              io << "  end\n"
              io << "  def " << fname << "=(val : Bool) : Bool\n"
              io << "    @raw[" << slot_idx << "] = val ? 1_u32 : 0_u32\n"
              io << "    val\n"
              io << "  end\n"
            when "f32"
              io << "\n  def " << fname << " : Float32\n"
              io << "    Pointer(Float32).new(@raw.address)[" << slot_idx << "]\n"
              io << "  end\n"
              io << "  def " << fname << "=(val : Float32) : Float32\n"
              io << "    Pointer(Float32).new(@raw.address)[" << slot_idx << "] = val\n"
              io << "    val\n"
              io << "  end\n"
            when "ptr"
              elem_t = stmt.args.size >= 2 ? stmt.args[1].to_s.strip : nil
              ptr_t = elem_t ? "Pointer(#{elem_t})" : "Pointer(UInt32)"
              param_t = elem_t ? "Pointer(#{elem_t})" : "Pointer"
              io << "\n  def " << fname << " : " << ptr_t << "\n"
              io << "    " << ptr_t << ".new(@raw[" << slot_idx << "].to_u64)\n"
              io << "  end\n"
              io << "  def " << fname << "=(p : " << param_t << ") : Nil\n"
              io << "    @raw[" << slot_idx << "] = (p.address & 0xFFFFFFFF_u32).to_u32\n"
              io << "    nil\n"
              io << "  end\n"
              io << "  def " << fname << "_address : UInt32\n"
              io << "    @raw[" << slot_idx << "]\n"
              io << "  end\n"
            when "flags"
              enum_t = stmt.args.size >= 2 ? stmt.args[1].to_s.strip : "UInt32"
              io << "\n  def " << fname << " : " << enum_t << "\n"
              io << "    " << enum_t << ".new(@raw[" << slot_idx << "])\n"
              io << "  end\n"
              io << "  def " << fname << "=(val : " << enum_t << ") : UInt32\n"
              io << "    u = val.value.to_u32!\n"
              io << "    @raw[" << slot_idx << "] = u\n"
              io << "    u\n"
              io << "  end\n"
              io << "  def " << fname << "=(val : UInt32 | Int32) : UInt32\n"
              io << "    u = val.to_u32!\n"
              io << "    @raw[" << slot_idx << "] = u\n"
              io << "    u\n"
              io << "  end\n"
            end
          elsif !stmt.is_a?(Crystal::Nop)
            io << "\n  " << stmt.to_s << "\n"
          end
        end
        io << "end\n"
      end

      parse_macro_generated_code(code, "native_descriptor!(#{type_name})", call)
    end

    private def expand_bake_pack(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.size < 2
      pak_name = extract_macro_str(call.args[0])
      src_dir_rel = extract_macro_str(call.args[1])
      zone_name = "default"
      call.named_args.try(&.each do |na|
        zone_name = extract_macro_str(na.value) if na.name == "zone"
      end)

      full_dir = resolve_asset_path(src_dir_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_full = File.join(base_dir, pak_name)

      if Dir.exists?(full_dir)
        raw_items = [] of Tuple(String, Bytes, UInt16)
        abs_root = File.expand_path(full_dir).gsub('\\', '/').rstrip('/')
        Dir.glob("#{abs_root}/**/*").sort!.each do |f|
          next unless File.file?(f)
          rel = f.gsub('\\', '/')[(abs_root.size + 1)..-1]
          raw_items << {rel, File.read(f).to_slice, 0_u16}
        end
        zid = Citrine::ISO::DiscManifest.current.zone_id_for(zone_name)
        arch = Citrine::ISO::PakBuilder.build(raw_items, name: pak_name.upcase, zone_id: zid)
        File.write(out_full, arch.bytes)
        Citrine::ISO::DiscManifest.current.add_file(out_full, pak_name)
      end
      Crystal::StringLiteral.new(pak_name)
    end

    private def expand_bake_video(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      src_rel = extract_macro_str(call.args[0])
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil
      fps = 15
      width = 320
      height = 224
      loop_vid = false
      call.named_args.try(&.each do |na|
        case na.name
        when "fps"    then fps = na.value.to_s.to_i? || fps
        when "width"  then width = na.value.to_s.to_i? || width
        when "height" then height = na.value.to_s.to_i? || height
        when "loop"   then loop_vid = (na.value.to_s == "true")
        end
      end)

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_target = target_rel || File.basename(src_rel).sub(/\.(mp4|mkv|avi|mov|webm)$/i, ".cvf")
      out_full = File.join(base_dir, out_target)

      if File.exists?(full_src) && !full_src.downcase.ends_with?(".cvf")
        is_stale = !File.exists?(out_full) || (File.info(full_src).modification_time > File.info(out_full).modification_time)
        if is_stale && Importers::FluoriteMedia.ffmpeg_installed?
          Importers::FluoriteMedia.convert_to_cvf(full_src, out_full, fps: fps, width: width, height: height, loop_video: loop_vid) rescue nil
        end
      end

      asset = Citrine::ISO::DiscManifest.current.add_video(
        File.exists?(out_full) ? out_full : full_src,
        out_target,
        fps: fps,
        width: width,
        height: height
      )
      Crystal::StringLiteral.new(asset.target_name)
    end

    private def expand_bake_font(call : Crystal::Call) : Crystal::ASTNode
      return Crystal::StringLiteral.new("") if call.args.empty?
      src_rel = extract_macro_str(call.args[0])
      target_rel = (call.args.size > 1 && call.args[1].is_a?(Crystal::StringLiteral)) ? call.args[1].as(Crystal::StringLiteral).value : nil
      pt_size = 16
      call.named_args.try(&.each do |na|
        pt_size = na.value.to_s.to_i? || pt_size if na.name == "size"
      end)

      full_src = resolve_asset_path(src_rel)
      base_dir = @filename ? File.dirname(@filename.not_nil!) : "."
      out_target = target_rel || File.basename(src_rel).sub(/\.(ttf|otf|fnt)$/i, ".cbf")
      out_full = File.join(base_dir, out_target)

      if File.exists?(full_src) && !full_src.downcase.ends_with?(".cbf")
        is_stale = !File.exists?(out_full) || (File.info(full_src).modification_time > File.info(out_full).modification_time)
        if is_stale
          begin
            ext = File.extname(full_src).downcase
            fnt = ext == ".fnt" ? Importers::FontImporter.import_fnt(File.read(full_src), File.basename(src_rel, ext)) : Importers::FontImporter.import_ttf(File.read(full_src).to_slice, pt_size, File.basename(src_rel, ext))
            File.write(out_full, fnt.to_cbf)
          rescue
          end
        end
      end

      asset = Citrine::ISO::DiscManifest.current.add_file(
        File.exists?(out_full) ? out_full : full_src,
        out_target
      )
      Crystal::StringLiteral.new(asset.target_name)
    end
  end
end
