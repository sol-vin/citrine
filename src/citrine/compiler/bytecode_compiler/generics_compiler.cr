require "compiler/crystal/syntax"
require "./types"
require "../opcode"
require "../register_alloc"
require "../stdlib_prelude"

module Citrine
  # AST transformer substituting generic type parameters (`T -> Int32`, `A -> String`)
  # across field declarations, method restrictions, return types, casts, and nested generics.
  class GenericSubstituter < Crystal::Transformer
    def initialize(@type_map : Hash(String, Crystal::ASTNode), @compiler : BytecodeCompiler)
    end

    def transform(node : Crystal::Path)
      if node.names.size == 1 && (sub = @type_map[node.names[0]]?)
        return sub.clone
      end
      node
    end

    def transform(node : Crystal::Generic)
      new_type_vars = node.type_vars.map { |tv| tv.transform(self).as(Crystal::ASTNode) }
      g = Crystal::Generic.new(node.name, new_type_vars)
      base_name = node.name.to_s.gsub(/^::/, "")
      if @compiler.generic_template_exists?(base_name)
        concrete = @compiler.ensure_generic_instantiated(base_name, new_type_vars.map(&.to_s))
        return Crystal::Path.new([concrete])
      end
      g
    end

    def transform(node : Crystal::Call)
      new_obj = node.obj.try { |o| o.transform(self).as(Crystal::ASTNode) }
      new_args = node.args.map { |a| a.transform(self).as(Crystal::ASTNode) }
      new_block = node.block.try { |b| b.transform(self).as(Crystal::Block) }
      new_barg = node.block_arg.try { |ba| ba.transform(self).as(Crystal::ASTNode) }
      new_named = node.named_args.try(&.map do |na|
        Crystal::NamedArgument.new(na.name, na.value.transform(self).as(Crystal::ASTNode))
      end)
      res = Crystal::Call.new(new_obj, node.name, new_args, block: new_block, block_arg: new_barg, named_args: new_named, global: node.global?)
      res.has_parentheses = node.has_parentheses?
      res
    end
  end

  class BytecodeCompiler
    def generic_template_exists?(name : String) : Bool
      prog = @program
      return false unless prog
      prog.generic_structs.has_key?(name) || prog.generic_structs.has_key?(name.split("::").last)
    end

    def mangle_generic_name(base_name : String, type_args : Array(String)) : String
      clean_base = base_name.gsub(/^::/, "").gsub("::", "_")
      clean_args = type_args.map do |ta|
        normalize_type_name(ta).gsub(/[^a-zA-Z0-9_]/, "_")
      end
      "#{clean_base}__#{clean_args.join("__")}"
    end

    def ensure_generic_instantiated(base_name : String, raw_type_args : Array(String)) : String
      prog = @program
      clean_base = base_name.gsub(/^::/, "")
      return clean_base unless prog
      tmpl = prog.generic_structs[clean_base]? || prog.generic_structs[clean_base.split("::").last]?
      return clean_base unless tmpl

      norm_args = raw_type_args.map { |ta| normalize_type_name(ta) }
      mangled = mangle_generic_name(clean_base, norm_args)
      return mangled if prog.structs.has_key?(mangled)

      prog.structs[mangled] = Crystal::ClassDef.new(Crystal::Path.new([mangled]), Crystal::Nop.new, nil, nil, tmpl.abstract?, tmpl.struct?)

      type_map = Hash(String, Crystal::ASTNode).new
      (tmpl.type_vars || [] of String).each_with_index do |tv, idx|
        concrete_str = norm_args[idx]? || "Int32"
        parsed_t = begin
          Crystal::Parser.parse("x : #{concrete_str}").as(Crystal::TypeDeclaration).declared_type
        rescue
          Crystal::Path.new([concrete_str])
        end
        type_map[tv] = parsed_t
      end

      subst = GenericSubstituter.new(type_map, self)
      new_body = tmpl.body.clone.transform(subst)
      new_sc = tmpl.superclass.try { |sc| sc.clone.transform(subst).as(Crystal::ASTNode) }
      specialized = Crystal::ClassDef.new(
        Crystal::Path.new([mangled]),
        new_body,
        new_sc,
        nil,
        tmpl.abstract?,
        tmpl.struct?
      )
      prog.structs[mangled] = specialized

      scan_and_instantiate_generics(new_body)
      if @classes.size > 0 && !@classes.has_key?(mangled)
        ensure_class_extracted(mangled, prog)
      end
      mangled
    end

    # Lazily registers memoized stdlib templates only when referenced by the program.
    private def ensure_builtin_exception_class(program : ParsedProgram)
      unless program.generic_structs.has_key?("Set")
        program.generic_structs["Set"] = StdlibPrelude.set_def
      end
      unless program.generic_structs.has_key?("Deque")
        program.generic_structs["Deque"] = StdlibPrelude.deque_def
      end

      uses_bit_array = StdlibPrelude.program_mentions?(program, "BitArray")
      if uses_bit_array && !program.structs.has_key?("BitArray")
        program.structs["BitArray"] = StdlibPrelude.bit_array_def
      end

      if (StdlibPrelude.program_mentions?(program, "Vector3") || StdlibPrelude.program_mentions?(program, "Camera3D")) && !program.structs.has_key?("Vector3")
        program.structs["Vector3"] = StdlibPrelude.vector3_def
        program.structs["Citrine::Vector3"] ||= program.structs["Vector3"]
      end

      if StdlibPrelude.program_mentions?(program, "Camera3D") && !program.structs.has_key?("Camera3D")
        program.structs["Camera3D"] = StdlibPrelude.camera3d_def
        program.structs["Citrine::Camera3D"] ||= program.structs["Camera3D"]
      end

      uses_sprite_sheet = StdlibPrelude.program_mentions?(program, "SpriteSheet") ||
                          StdlibPrelude.program_mentions?(program, ".sheet(")

      uses_rect = (StdlibPrelude.program_mentions?(program, "Rect") && !(!StdlibPrelude.program_mentions?(program, "Citrine::Rect") && !StdlibPrelude.program_mentions?(program, "Rect.") && !StdlibPrelude.program_mentions?(program, ": Rect") && program.structs.has_key?("Rectangle"))) ||
                  (StdlibPrelude.program_mentions?(program, "Rectangle") && !program.structs.has_key?("Rectangle")) ||
                  StdlibPrelude.program_mentions?(program, "Citrine::Rectangle") ||
                  StdlibPrelude.program_mentions?(program, "draw_rectangle_rec") ||
                  uses_sprite_sheet
      if uses_rect && !program.structs.has_key?("Rect")
        program.structs["Rect"] = StdlibPrelude.rect_def
        program.structs["Rectangle"] = program.structs["Rect"] unless program.structs.has_key?("Rectangle")
        program.structs["Citrine::Rect"] ||= program.structs["Rect"]
        program.structs["Citrine::Rectangle"] ||= program.structs["Rect"]
      end

      if StdlibPrelude.program_mentions?(program, "Random") && !program.structs.has_key?("Random")
        program.structs["Random"] = StdlibPrelude.random_def
        program.structs["Citrine::Random"] ||= program.structs["Random"]
      end

      uses_video_stream = StdlibPrelude.program_mentions?(program, "VideoStream") ||
                          StdlibPrelude.program_mentions?(program, "Citrine::Video") ||
                          (StdlibPrelude.program_mentions?(program, "Video.") && !program.structs.has_key?("Video"))
      if uses_video_stream && !program.structs.has_key?("VideoStream")
        program.structs["VideoStream"] = StdlibPrelude.video_stream_def
        program.structs["Citrine::VideoStream"] ||= program.structs["VideoStream"]
        program.structs["Video"] = program.structs["VideoStream"] unless program.structs.has_key?("Video")
        program.structs["Citrine::Video"] ||= program.structs["VideoStream"]
      end

      uses_music = StdlibPrelude.program_mentions?(program, "Citrine::Music") ||
                   (StdlibPrelude.program_mentions?(program, "Music") && !program.structs.has_key?("Music")) ||
                   StdlibPrelude.program_mentions?(program, "load_music_stream") ||
                   StdlibPrelude.program_mentions?(program, "play_music_stream")
      if uses_music && !program.structs.has_key?("Music")
        program.structs["Music"] = StdlibPrelude.music_def
        program.structs["Citrine::Music"] ||= program.structs["Music"]
      end

      uses_font = StdlibPrelude.program_mentions?(program, "Font")
      if uses_font && !program.structs.has_key?("Font")
        program.structs["Font"] = StdlibPrelude.font_def
        program.structs["Citrine::Font"] ||= program.structs["Font"]
      end

      uses_texture = uses_video_stream || uses_sprite_sheet || StdlibPrelude.program_mentions?(program, "Texture")
      if uses_texture && !program.structs.has_key?("Texture")
        program.structs["Texture"] = StdlibPrelude.texture_def
        program.structs["Citrine::Texture"] ||= program.structs["Texture"]
      end

      if uses_sprite_sheet && !program.structs.has_key?("SpriteSheet")
        program.structs["SpriteSheet"] = StdlibPrelude.sprite_sheet_def
        program.structs["Citrine::SpriteSheet"] ||= program.structs["SpriteSheet"]
      end

      if StdlibPrelude.program_mentions?(program, "Sound") && !program.structs.has_key?("Sound")
        program.structs["Sound"] = StdlibPrelude.sound_def
        program.structs["Citrine::Sound"] ||= program.structs["Sound"]
      end

      uses_file_stream = uses_font ||
                         uses_music ||
                         StdlibPrelude.program_mentions?(program, "FileStream") ||
                         StdlibPrelude.program_mentions?(program, "File::Stream") ||
                         StdlibPrelude.program_mentions?(program, ".open(") ||
                         StdlibPrelude.program_mentions?(program, "File.open")
      if uses_file_stream && !program.structs.has_key?("FileStream")
        program.structs["FileStream"] = StdlibPrelude.file_stream_def
      end

      uses_exceptions = uses_bit_array ||
                        uses_file_stream ||
                        StdlibPrelude.program_mentions?(program, "Exception") ||
                        StdlibPrelude.program_mentions?(program, "DivisionByZeroError") ||
                        StdlibPrelude.program_mentions?(program, "File") ||
                        StdlibPrelude.program_mentions?(program, "raise") ||
                        StdlibPrelude.program_mentions?(program, "rescue") ||
                        StdlibPrelude.program_mentions?(program, "ensure") ||
                        StdlibPrelude.program_mentions?(program, "Set") ||
                        StdlibPrelude.program_mentions?(program, "Deque")

      if uses_exceptions
        program.structs["Exception"] ||= StdlibPrelude.exception_def
        program.structs["DivisionByZeroError"] ||= StdlibPrelude.division_by_zero_def
      end
    end

    private def instantiate_program_generics(program : ParsedProgram)
      return if program.generic_structs.empty?
      program.top_level_nodes.each { |n| scan_and_instantiate_generics(n) }
      program.defs.each_value { |d| scan_and_instantiate_generics(d) }
      program.structs.values.to_a.each { |c| scan_and_instantiate_generics(c) }
      program.modules.each_value { |m| scan_and_instantiate_generics(m) }
    end

    private def scan_and_instantiate_generics(node : Crystal::ASTNode?)
      return unless node
      case node
      when Crystal::Generic
        node.type_vars.each { |tv| scan_and_instantiate_generics(tv) }
        base = node.name.to_s.gsub(/^::/, "")
        if generic_template_exists?(base)
          ensure_generic_instantiated(base, node.type_vars.map(&.to_s))
          if (base == "Deque" || base == "Set") && (prog = @program) && !prog.structs.has_key?("Exception")
            prog.structs["Exception"] = StdlibPrelude.exception_def
          end
        end
      when Crystal::Expressions
        node.expressions.each { |e| scan_and_instantiate_generics(e) }
      when Crystal::ClassDef
        scan_and_instantiate_generics(node.superclass)
        scan_and_instantiate_generics(node.body)
      when Crystal::ModuleDef
        scan_and_instantiate_generics(node.body)
      when Crystal::Def
        node.args.each { |a| scan_and_instantiate_generics(a.restriction); scan_and_instantiate_generics(a.default_value) }
        scan_and_instantiate_generics(node.return_type)
        scan_and_instantiate_generics(node.body)
      when Crystal::TypeDeclaration
        scan_and_instantiate_generics(node.declared_type)
        scan_and_instantiate_generics(node.value)
      when Crystal::UninitializedVar
        scan_and_instantiate_generics(node.declared_type)
      when Crystal::Assign
        scan_and_instantiate_generics(node.target)
        scan_and_instantiate_generics(node.value)
      when Crystal::OpAssign
        scan_and_instantiate_generics(node.target)
        scan_and_instantiate_generics(node.value)
      when Crystal::MultiAssign
        node.targets.each { |t| scan_and_instantiate_generics(t) }
        node.values.each { |v| scan_and_instantiate_generics(v) }
      when Crystal::If
        scan_and_instantiate_generics(node.cond)
        scan_and_instantiate_generics(node.then)
        scan_and_instantiate_generics(node.else)
      when Crystal::Unless
        scan_and_instantiate_generics(node.cond)
        scan_and_instantiate_generics(node.then)
        scan_and_instantiate_generics(node.else)
      when Crystal::While
        scan_and_instantiate_generics(node.cond)
        scan_and_instantiate_generics(node.body)
      when Crystal::Until
        scan_and_instantiate_generics(node.cond)
        scan_and_instantiate_generics(node.body)
      when Crystal::Case
        scan_and_instantiate_generics(node.cond)
        node.whens.each do |w|
          w.conds.each { |c| scan_and_instantiate_generics(c) }
          scan_and_instantiate_generics(w.body)
        end
        scan_and_instantiate_generics(node.else)
      when Crystal::ExceptionHandler
        scan_and_instantiate_generics(node.body)
        node.rescues.try(&.each do |r|
          r.types.try(&.each { |rt| scan_and_instantiate_generics(rt) })
          scan_and_instantiate_generics(r.body)
        end)
        scan_and_instantiate_generics(node.else)
        scan_and_instantiate_generics(node.ensure)
      when Crystal::IsA
        scan_and_instantiate_generics(node.obj)
        scan_and_instantiate_generics(node.const)
      when Crystal::Cast, Crystal::NilableCast
        scan_and_instantiate_generics(node.obj)
        scan_and_instantiate_generics(node.to)
      when Crystal::ArrayLiteral
        if nm = node.name
          if nm.is_a?(Crystal::Generic)
            scan_and_instantiate_generics(nm)
          elsif generic_template_exists?(nm.to_s)
            elem_t = node.of ? normalize_type_name(node.of.to_s) : (infer_expr_type(node.elements.first?) || "Int32")
            ensure_generic_instantiated(nm.to_s, [elem_t])
          end
        end
        scan_and_instantiate_generics(node.of)
        node.elements.each { |e| scan_and_instantiate_generics(e) }
      when Crystal::Select
        node.whens.each do |w|
          w.conds.each { |c| scan_and_instantiate_generics(c) }
          scan_and_instantiate_generics(w.body)
        end
        scan_and_instantiate_generics(node.else)
      when Crystal::OffsetOf
        scan_and_instantiate_generics(node.offsetof_type)
      when Crystal::TypeOf
        node.expressions.each { |e| scan_and_instantiate_generics(e) }
      when Crystal::DoubleSplat, Crystal::SizeOf, Crystal::InstanceSizeOf, Crystal::AlignOf, Crystal::InstanceAlignOf
        scan_and_instantiate_generics(node.exp)
      when Crystal::HashLiteral
        if of_e = node.of
          scan_and_instantiate_generics(of_e.key)
          scan_and_instantiate_generics(of_e.value)
        end
        node.entries.each { |en| scan_and_instantiate_generics(en.key); scan_and_instantiate_generics(en.value) }
      when Crystal::TupleLiteral
        node.elements.each { |e| scan_and_instantiate_generics(e) }
      when Crystal::NamedTupleLiteral
        node.entries.each { |en| scan_and_instantiate_generics(en.value) }
      when Crystal::ProcLiteral
        scan_and_instantiate_generics(node.def)
      when Crystal::Return, Crystal::Break, Crystal::Next, Crystal::Splat
        scan_and_instantiate_generics(node.exp)
      when Crystal::BinaryOp
        scan_and_instantiate_generics(node.left)
        scan_and_instantiate_generics(node.right)
      when Crystal::Call
        scan_and_instantiate_generics(node.obj)
        node.args.each { |a| scan_and_instantiate_generics(a) }
        node.named_args.try(&.each { |na| scan_and_instantiate_generics(na.value) })
        scan_and_instantiate_generics(node.block_arg)
        if blk = node.block
          scan_and_instantiate_generics(blk.body)
        end
      end
    end
  end
end
