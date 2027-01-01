module Citrine
  class CompiledFunction
    property name : String
    property argc : UInt8
    property num_registers : UInt8
    property code_offset : UInt32 = 0_u32
    property instruction_count : UInt32 = 0_u32
    property instructions : Array(Instruction)

    def initialize(@name : String, @argc : UInt8 = 0_u8)
      @num_registers = @argc
      @instructions = [] of Instruction
    end
  end

  enum ConstType : UInt8
    Nil     = 0
    Bool    = 1
    Int32   = 2
    Float32 = 3
    Vec2    = 4
    Color   = 5
    String  = 6
  end

  struct ConstValue
    getter type : ConstType
    getter int_val : Int32
    getter uint_val : UInt32
    getter float_val : Float32
    getter float_val2 : Float32
    getter str_val : String

    def initialize(
      @type : ConstType,
      @int_val : Int32 = 0,
      @uint_val : UInt32 = 0_u32,
      @float_val : Float32 = 0.0_f32,
      @float_val2 : Float32 = 0.0_f32,
      @str_val : String = "",
    )
    end
  end

  class ModuleInfo
    getter module_id : UInt32
    getter name : String
    getter methods : Hash(String, Crystal::Def)
    getter included_module_ids : Array(UInt32) = [] of UInt32
    property method_missing_macro : Crystal::Macro? = nil

    def initialize(@module_id : UInt32, @name : String)
      @methods = Hash(String, Crystal::Def).new
    end
  end

  class ClassInfo
    getter class_id : UInt32
    getter name : String
    property superclass_name : String? = nil
    property superclass_id : UInt32? = nil
    property included_module_ids : Array(UInt32) = [] of UInt32
    property is_abstract : Bool = false
    property is_struct : Bool = false
    property scratch_only : Bool = false
    property abstract_methods : Set(String) = Set(String).new
    property method_missing_macro : Crystal::Macro? = nil
    getter delegates : Array(Tuple(String, Crystal::ASTNode)) = [] of Tuple(String, Crystal::ASTNode)
    getter fields : Hash(String, Int32)
    getter field_types : Hash(String, String)
    getter field_defaults : Hash(String, Crystal::ASTNode)
    getter methods : Hash(String, Crystal::Def)
    getter method_return_types : Hash(String, String)
    getter class_fields : Hash(String, Int32)
    getter class_methods : Hash(String, Crystal::Def)

    def initialize(@class_id : UInt32, @name : String)
      @fields = Hash(String, Int32).new
      @field_types = Hash(String, String).new
      @field_defaults = Hash(String, Crystal::ASTNode).new
      @methods = Hash(String, Crystal::Def).new
      @method_return_types = Hash(String, String).new
      @class_fields = Hash(String, Int32).new
      @class_methods = Hash(String, Crystal::Def).new
    end

    def field_index(name : String) : Int32
      clean = name.starts_with?("@") ? name[1..-1] : name
      if idx = @fields[clean]?
        idx
      else
        idx = @fields.size
        @fields[clean] = idx
        idx
      end
    end

    def ancestor_ids(all_classes : Hash(String, ClassInfo)) : Array(UInt32)
      res = [@class_id] + @included_module_ids
      if sc_name = @superclass_name
        if sc_info = all_classes[sc_name]?
          res += sc_info.ancestor_ids(all_classes)
        end
      end
      res.uniq
    end
  end

  class BreakScope
    getter jumps : Array(Int32)
    getter result_reg : UInt8
    getter unwind_depth : Int32

    def initialize(@result_reg : UInt8, @unwind_depth : Int32 = 0, @jumps : Array(Int32) = [] of Int32)
    end
  end

  class NextScope
    getter jumps : Array(Int32)
    getter result_reg : UInt8?
    getter unwind_depth : Int32

    def initialize(@result_reg : UInt8? = nil, @unwind_depth : Int32 = 0, @jumps : Array(Int32) = [] of Int32)
    end
  end

  class UnwindEntry
    getter ensure_node : Crystal::ASTNode?
    getter has_exc_frame : Bool

    def initialize(@ensure_node : Crystal::ASTNode?, @has_exc_frame : Bool = true)
    end
  end

  struct WithScopeEntry
    getter reg : UInt8?
    getter type_name : String?
    getter cls : ClassInfo?
    getter mod_path : Crystal::Path?

    def initialize(
      @reg : UInt8? = nil,
      @type_name : String? = nil,
      @cls : ClassInfo? = nil,
      @mod_path : Crystal::Path? = nil,
    )
    end
  end

  class YieldContext
    getter block : Crystal::Block
    getter self_var_name : String?
    getter caller_self_reg : UInt8?
    getter caller_class : ClassInfo?
    getter call_break_scope : BreakScope
    getter caller_inline_return_scopes : Array(BreakScope)
    getter caller_namespace : String?
    getter caller_with_scopes : Array(WithScopeEntry)

    def initialize(
      @block : Crystal::Block,
      @self_var_name : String?,
      @caller_self_reg : UInt8?,
      @caller_class : ClassInfo?,
      @call_break_scope : BreakScope,
      @caller_inline_return_scopes : Array(BreakScope),
      @caller_namespace : String? = nil,
      @caller_with_scopes : Array(WithScopeEntry) = [] of WithScopeEntry,
    )
    end
  end
end
