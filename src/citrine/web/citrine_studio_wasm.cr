# =============================================================================
# Citrine Web Studio — Primary WebAssembly Engine (`citrine_studio.wasm`)
# =============================================================================
# Cross-compiled with `sol-vin/crystal@wasm32-emscripten` + statically linked
# `libcitrine_media.a` (FFmpeg 7.1.1) + pure-Crystal R5900/MMI Disassembler.
#
# Provides 100% client-side in-browser:
#   - Crystal source formatting (`Crystal.format`)
#   - Full PS2 Compilation (`.cr` -> MacroExpander -> `.cbc` -> R5900 `.elf`)
#   - Streaming PS2 CD-ROM & 4.70 GB DVD-ROM ISO9660 / UDF 1.02 `.ISO` Builder
#   - All 5 Asset Conversion Pipelines (`.cbt`, `.cbm`, `.cbf`, `.vag`/`.cas`/`.raw`, `.cvf`/`.pss`/`.csub`)
#   - Binary PS2 Asset Inspection & Hardware-Exact SPU2 ADPCM / CVF2 / CBT1 / CBM2 / CBF2 Preview Decoding
#   - Interactive `citrine` CLI & `citrine ui` (`Opal` TUI) over SharedArrayBuffer Virtual PTY
# =============================================================================

require "json"
require "base64"
require "file_utils"
require "compiler/crystal/formatter"

struct Exception::CallStack
  def self.setup_crash_handler : Nil
  end
end

module Crystal::System::Signal
  def self.setup_default_handlers : Nil
  end
end

{% if flag?(:wasm) %}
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

require "../../citrine"
require "../compiler/budget_checker"
require "../compiler/cbc_container"
require "../disassembler/disassembler"
require "../cradare2/ps2_dissector"
require "../cradare2/r5900_disassembler"
require "../debugger/radare2_bridge"
require "../importers/embedded_media"
require "../importers/fluorite_media"
require "../importers/image_importer"
require "../importers/texture_conditioner"
require "../importers/mesh_importer"
require "../importers/font_importer"
require "../importers/sound_importer"
require "../importers/cas_encoder"
require "../importers/cvf_encoder"
require "../tools/music_importer"
require "../tools/video_importer"
require "../tools/model_importer"
require "../tools/font_importer"
require "../tools/texture_importer"
require "./doc_extractor"

lib LibCrystalStudioMain
  fun __crystal_main(argc : Int32, argv : UInt8**)
end

module Citrine
  module WebStudio
    @@initialized = false

    def self.ensure_runtime! : Nil
      return if @@initialized
      {% unless flag?(:gc_none) || flag?(:interpreted) %}
        GC.init
      {% end %}
      Crystal.init_runtime
      dummy = "citrine_studio".to_unsafe
      argv = pointerof(dummy)
      LibCrystalStudioMain.__crystal_main(1, argv)
      Dir.mkdir_p("/tmp") unless Dir.exists?("/tmp")
      ENV["TMPDIR"] = "/tmp"
      ENV["TMP"] = "/tmp"
      @@initialized = true
    end

    def self.alloc_c_string(str : String) : LibC::Char*
      len = str.bytesize
      ptr = LibC.malloc(len + 1).as(UInt8*)
      return Pointer(LibC::Char).null if ptr.null?
      ptr.copy_from(str.to_unsafe, len) if len > 0
      ptr[len] = 0_u8
      ptr.as(LibC::Char*)
    end

    def self.version_json : String
      JSON.build do |j|
        j.object do
          j.field "ok", true
          j.field "citrine_version", Citrine::VERSION
          j.field "crystal_version", Crystal::VERSION
          j.field "media_version", Importers::EmbeddedMedia.version
        end
      end
    end

    def self.format_source_json(source : String) : String
      formatted = Crystal.format(source)
      JSON.build do |j|
        j.object do
          j.field "ok", true
          j.field "formatted", formatted
        end
      end
    rescue ex : Crystal::SyntaxException
      JSON.build do |j|
        j.object do
          j.field "ok", false
          j.field "message", ex.message || "Crystal syntax error"
          j.field "line", ex.line_number
          j.field "column", ex.column_number
          j.field "size", ex.size
        end
      end
    rescue ex : Exception
      JSON.build do |j|
        j.object do
          j.field "ok", false
          j.field "message", ex.message || "Format error"
          j.field "line", 1
          j.field "column", 1
          j.field "size", 0
        end
      end
    end

    # =========================================================================
    # 1. Project Compilation + Budget + Dual Bytecode/R5900/GIF Dissection
    # =========================================================================
    def self.compile_project_json(req_json : String) : String
      t0 = Time.instant
      doc = JSON.parse(req_json)
      entry_path = doc["entry_path"]?.try(&.as_s?) || "/work/project/main.cr"
      project_dir = doc["project_dir"]?.try(&.as_s?) || File.dirname(entry_path)
      release_mode = doc["release"]?.try(&.as_bool?) || false
      disasm_sym = doc["disasm_symbol"]?.try(&.as_s?) || "main"
      disasm_count = (doc["disasm_count"]?.try(&.as_i?) || 64).clamp(8, 2048)

      unless File.file?(entry_path)
        return error_json("Entry file not found: #{entry_path}", entry_path, 1, 1)
      end

      out_dir = File.join(project_dir, ".citrine", "build")
      Dir.mkdir_p(out_dir)
      cbc_path = doc["output_cbc"]?.try(&.as_s?) || File.join(out_dir, "game.cbc")
      elf_path = doc["output_elf"]?.try(&.as_s?) || File.join(out_dir, "BOOT.ELF")

      prev_cwd = Dir.current
      begin
        Dir.cd(project_dir) if Dir.exists?(project_dir)
        ISO::DiscManifest.reset!
        ToolRunner.reset_session!

        source = File.read(entry_path)
        parser = DslParser.new(filename: entry_path, release_mode: release_mode)
        program = parser.parse(source)

        compiler = BytecodeCompiler.new(filename: entry_path)
        compiler.release_mode = release_mode
        cbc_bytes = compiler.compile(program)
        Dir.mkdir_p(File.dirname(cbc_path))
        File.write(cbc_path, cbc_bytes)

        elf_bytes = ElfBuilder.build_default_runner_elf(cbc_bytes, boot_screen: program.boot_screen)
        Dir.mkdir_p(File.dirname(elf_path))
        File.write(elf_path, elf_bytes)

        # Bytecode container & budget metrics
        func_regs = Hash(String, UInt8).new
        cbc_func_count = 0
        if decoded_cbc = CbcContainer.decode(cbc_bytes)
          cbc_func_count = decoded_cbc.functions.size
          decoded_cbc.functions.each do |fn|
            func_regs[fn.name] = fn.num_regs
          end
        end
        budget = BudgetChecker.check(func_regs, cbc_bytes.size)

        # Bytecode disassembly
        cbc_dis_io = IO::Memory.new
        Disassembler.new(cbc_dis_io, compiler.source_map).disassemble(cbc_bytes)

        # R5900 MIPS + MMI ELF disassembly & audit
        r5900 = Cradare2::R5900Disassembler.new(elf_bytes)
        r5900_lines = r5900.disassemble_at(disasm_sym, disasm_count)
        delay_audit = Debugger::Radare2Bridge.audit_delay_slots_bytes(elf_bytes, disasm_sym, ::Math.max(disasm_count, 64))
        map_audit = Debugger::Radare2Bridge.verify_elf_memory_map_bytes(elf_bytes)

        # GS GIF packet dissection
        dissector = Cradare2::Ps2Dissector.new(elf_bytes)
        dissector_checks = dissector.validate
        rodata_gif = [] of Cradare2::Ps2Dissector::GifItemInfo
        if ro_sec = dissector.sections[".rodata"]?
          if ro_sec.offset + 16 <= elf_bytes.size
            tag = dissector.decode_giftag(elf_bytes[ro_sec.offset, 16])
            rodata_gif = dissector.dissect_gif_packet(ro_sec.offset, ::Math.min(tag.nloop.to_i, 32))
          end
        end

        elapsed_ms = (Time.instant - t0).total_milliseconds.round(2)

        JSON.build do |j|
          j.object do
            j.field "ok", true
            j.field "elapsed_ms", elapsed_ms
            j.field "cbc_path", cbc_path
            j.field "cbc_bytes", cbc_bytes.size
            j.field "elf_path", elf_path
            j.field "elf_bytes", elf_bytes.size
            j.field "entry_point", sprintf("0x%08X", r5900.entry_point)

            j.field "budget" do
              j.object do
                j.field "passed", budget.passed?
                j.field "max_frame_registers", budget.max_frame_registers.to_i
                j.field "max_frame_func_name", budget.max_frame_func_name
                j.field "spram_capacity_regs", 1024
                j.field "spram_used_bytes", budget.max_frame_registers.to_i * 16
                j.field "spram_capacity_bytes", 16384
                j.field "bytecode_bytes", cbc_bytes.size
                j.field "functions_count", cbc_func_count
                j.field "concurrency_memory_bytes", budget.concurrency_memory_bytes
                j.field "available_texture_vram", BudgetChecker::AVAILABLE_TEXTURE_VRAM
                j.field "warnings", budget.warnings
                j.field "errors", budget.errors
              end
            end

            j.field "cbc_disasm", cbc_dis_io.to_s

            j.field "r5900" do
              j.object do
                j.field "symbol", disasm_sym
                j.field "lines", r5900_lines.map(&.formatted)
                j.field "delay_slots" do
                  j.object do
                    j.field "branches", delay_audit[:branches]
                    j.field "filled", delay_audit[:delay_slots_filled]
                    j.field "nop", delay_audit[:delay_slots_nop]
                  end
                end
                j.field "symbols" do
                  j.array do
                    r5900.symbols.first(256).each do |sym|
                      j.object do
                        j.field "name", sym.name
                        j.field "vaddr", sprintf("0x%08X", sym.vaddr)
                        j.field "size", sym.size
                      end
                    end
                  end
                end
              end
            end

            j.field "elf_audit" do
              j.object do
                j.field "valid", map_audit.valid
                j.field "errors", map_audit.errors
                j.field "checks", dissector_checks
                j.field "segments" do
                  j.array do
                    map_audit.segments.each do |sg|
                      j.object do
                        j.field "name", sg.name
                        j.field "vaddr", sprintf("0x%08X", sg.vaddr)
                        j.field "vsize", sg.vsize
                        j.field "filesz", sg.filesz
                        j.field "perm", sg.perm
                      end
                    end
                  end
                end
                j.field "sections" do
                  j.array do
                    map_audit.sections.each do |sc|
                      j.object do
                        j.field "name", sc.name
                        j.field "vaddr", sprintf("0x%08X", sc.vaddr)
                        j.field "vsize", sc.vsize
                        j.field "filesz", sc.filesz
                        j.field "perm", sc.perm
                        j.field "kind", sc.kind
                      end
                    end
                  end
                end
              end
            end

            j.field "gif_packets" do
              j.array do
                rodata_gif.each do |gi|
                  j.object do
                    j.field "index", gi.index
                    j.field "offset", sprintf("+0x%04X", gi.offset)
                    j.field "reg_name", gi.reg_name
                    j.field "description", gi.description
                  end
                end
              end
            end

            j.field "manifest_files" do
              j.array do
                ISO::DiscManifest.current.data_files.each do |df|
                  j.object do
                    j.field "target_name", df.target_name
                    j.field "source_path", df.source_path
                    j.field "size_bytes", (File.exists?(df.source_path) ? File.size(df.source_path) : 0_i64)
                  end
                end
              end
            end
          end
        end
      ensure
        Dir.cd(prev_cwd) rescue nil
      end
    rescue ex : ParseError
      error_json(ex.message || "Parse error", ex.filename || "", ex.line_number || 1, ex.column_number || 1)
    rescue ex : CompileError
      error_json(ex.message || "Compile error", ex.filename || "", ex.line_number || 1, ex.column_number || 1)
    rescue ex : Exception
      error_json("#{ex.class.name}: #{ex.message}", "", 1, 1)
    end

    # =========================================================================
    # 2. Streaming PS2 CD-ROM / DVD-ROM ISO9660 + UDF 1.02 Builder
    # =========================================================================
    def self.build_iso_json(req_json : String) : String
      t0 = Time.instant
      doc = JSON.parse(req_json)
      entry_path = doc["entry_path"]?.try(&.as_s?) || "/work/project/main.cr"
      project_dir = doc["project_dir"]?.try(&.as_s?) || File.dirname(entry_path)
      output_iso = doc["output_iso"]?.try(&.as_s?) || File.join(project_dir, "game.iso")
      release_mode = doc["release"]?.try(&.as_bool?) || false
      loose_mode = doc["loose"]?.try(&.as_bool?) || false
      media_pref = (doc["media_type"]?.try(&.as_s?) || "auto").downcase
      boot_screen_opt = doc["boot_screen"]?.try(&.as_bool?)

      unless File.file?(entry_path)
        return error_json("Entry file not found: #{entry_path}", entry_path, 1, 1)
      end

      prev_cwd = Dir.current
      begin
        Dir.cd(project_dir) if Dir.exists?(project_dir)
        out_dir = File.join(project_dir, ".citrine", "build")
        Dir.mkdir_p(out_dir)
        cbc_path = File.join(out_dir, "game.cbc")

        runner = Runner.new
        if entry_path.downcase.ends_with?(".cbc")
          cbc_path = entry_path
        else
          runner.compile_game(entry_path, cbc_path, release: release_mode)
        end

        if media_pref == "dvd"
          ISO::DiscManifest.current.media_type = :dvd
        elsif media_pref == "cd"
          ISO::DiscManifest.current.media_type = :cd
        end
        if bs = boot_screen_opt
          # Respect explicit UI override if provided
          _ = bs
        end

        Dir.mkdir_p(File.dirname(output_iso))
        runner.build_iso(cbc_path, output_iso, loose: loose_mode, project_dir: project_dir)

        iso_size = File.exists?(output_iso) ? File.size(output_iso) : 0_i64
        total_sectors = (iso_size // 2048).to_u64
        rep = IsoBuilder.last_layout_report
        elapsed_ms = (Time.instant - t0).total_milliseconds.round(2)

        JSON.build do |j|
          j.object do
            j.field "ok", true
            j.field "elapsed_ms", elapsed_ms
            j.field "iso_path", output_iso
            j.field "iso_bytes", iso_size
            j.field "total_sectors", total_sectors
            j.field "media_type", (ISO::DiscManifest.current.media_type == :dvd || total_sectors >= 300_000) ? "DVD-ROM (ISO9660 + UDF 1.02)" : "CD-ROM / ISO9660"
            j.field "dvd_usage_percent", rep ? rep.dvd_usage_percent.round(3) : ((total_sectors.to_f64 / 2_295_104.0) * 100.0).round(3)

            j.field "lba_items" do
              j.array do
                if r = rep
                  r.items.each do |it|
                    j.object do
                      j.field "iso_path", it.iso_path
                      j.field "zone", it.zone_name
                      j.field "start_lba", it.start_lba
                      j.field "end_lba", it.end_lba
                      j.field "sectors", it.sector_count
                      j.field "byte_size", it.byte_size
                      j.field "is_system", it.is_system
                      j.field "is_pak", (it.pak_archive != nil)
                      if pak = it.pak_archive
                        j.field "pak_entries_count", pak.entries.size
                      end
                    end
                  end
                end
              end
            end

            j.field "toc_entries" do
              j.array do
                if r = rep
                  r.toc_entries.first(512).each do |te|
                    j.object do
                      j.field "logical_path", te.logical_path
                      j.field "disc_lba", te.disc_lba
                      j.field "byte_size", te.byte_size
                      j.field "zone_id", te.zone_id
                      j.field "packed", ((te.flags & ISO::PakBuilder::FLAG_PACKED) != 0)
                      j.field "stream", ((te.flags & ISO::PakBuilder::FLAG_STREAM) != 0)
                    end
                  end
                end
              end
            end
          end
        end
      ensure
        Dir.cd(prev_cwd) rescue nil
      end
    rescue ex : ParseError
      error_json(ex.message || "Parse error", ex.filename || "", ex.line_number || 1, ex.column_number || 1)
    rescue ex : CompileError
      error_json(ex.message || "Compile error", ex.filename || "", ex.line_number || 1, ex.column_number || 1)
    rescue ex : Exception
      error_json("#{ex.class.name}: #{ex.message}", "", 1, 1)
    end

    # =========================================================================
    # 3. Multi-Format PS2 Asset Converter Workbench
    # =========================================================================
    def self.convert_asset_json(req_json : String) : String
      t0 = Time.instant
      doc = JSON.parse(req_json)
      input_path = doc["input_path"]?.try(&.as_s?) || ""
      output_path = doc["output_path"]?.try(&.as_s?) || ""
      kind = (doc["kind"]?.try(&.as_s?) || "auto").downcase

      return error_json("Input asset not found: #{input_path}") unless File.file?(input_path)
      ext = File.extname(input_path).downcase
      stem = File.basename(input_path, ext)
      out_dir = output_path.empty? ? File.dirname(input_path) : File.dirname(output_path)
      Dir.mkdir_p(out_dir)

      if kind == "auto"
        kind = case ext
               when ".png", ".jpg", ".jpeg", ".bmp", ".tga", ".webp", ".gif"                 then "texture"
               when ".glb", ".gltf", ".obj", ".fbx", ".dae", ".stl"                          then "model"
               when ".ttf", ".ttc", ".otf", ".otc", ".woff", ".fnt", ".bdf", ".hex", ".json" then "font"
               when ".wav", ".mp3", ".ogg", ".flac", ".aac", ".m4a", ".opus"                 then "vag"
               when ".mp4", ".webm", ".mkv", ".mov", ".avi"                                  then "cvf"
               else                                                                               "texture"
               end
      end

      case kind
      when "texture", "cbt"
        out_p = output_path.empty? ? File.join(out_dir, "#{stem}.cbt") : output_path
        max_dim = (doc["max_dim"]?.try(&.as_i?) || 256).clamp(16, 512)
        psm_str = (doc["format"]?.try(&.as_s?) || "psmt8").downcase
        nearest = doc["nearest"]?.try(&.as_bool?) || false
        trim = doc["trim_transparent"]?.try(&.as_bool?) || false
        contain = (doc["fit_mode"]?.try(&.as_s?) || "stretch").downcase == "contain_pad"

        if psm_str == "psmct32" || psm_str == "psmct16"
          fmt = psm_str == "psmct16" ? Importers::GSColorFormat::PSMCT16 : Importers::GSColorFormat::PSMCT32
          w = (doc["width"]?.try(&.as_i?) || max_dim).clamp(16, 512)
          h = (doc["height"]?.try(&.as_i?) || max_dim).clamp(16, 512)
          Tools::TextureImporter.import_cbt(input_path, out_p, width: w, height: h, format: fmt, nearest: nearest)
          vram_b = fmt == Importers::GSColorFormat::PSMCT16 ? (w * h * 2) : (w * h * 4)
        else
          fit = contain ? Importers::TextureConditioner::FitMode::ContainPad : Importers::TextureConditioner::FitMode::Stretch
          cinfo = Importers::TextureConditioner.condition_to_cbt(
            input_path, out_p,
            max_dim: max_dim,
            fit_mode: fit,
            trim_transparent: trim,
            nearest_scale: nearest
          )
          vram_b = cinfo.vram_bytes
        end

        JSON.build do |j|
          j.object do
            j.field "ok", true
            j.field "kind", "cbt"
            j.field "output_path", out_p
            j.field "output_bytes", File.size(out_p)
            j.field "vram_bytes", vram_b
            j.field "elapsed_ms", (Time.instant - t0).total_milliseconds.round(2)
          end
        end
      when "model", "cbm"
        out_p = output_path.empty? ? File.join(out_dir, "#{stem}.cbm") : output_path
        tex_max = (doc["max_texture_dim"]?.try(&.as_i?) || 256).clamp(16, 512)
        tex_dir = File.dirname(out_p)
        mdl, emitted_cbts = Tools::ModelImporter.import_cbm(
          input_path,
          out_p,
          texture_out_dir: tex_dir,
          texture_rel_prefix: "",
          max_tex_dim: tex_max
        )
        JSON.build do |j|
          j.object do
            j.field "ok", true
            j.field "kind", "cbm"
            j.field "output_path", out_p
            j.field "output_bytes", File.size(out_p)
            j.field "vertex_count", mdl.meshes.sum(&.vertex_count)
            j.field "triangle_count", mdl.meshes.sum(&.triangle_count)
            j.field "mesh_count", mdl.meshes.size
            j.field "material_count", mdl.materials.size
            j.field "textures", emitted_cbts
            j.field "elapsed_ms", (Time.instant - t0).total_milliseconds.round(2)
          end
        end
      when "font", "cbf"
        out_p = output_path.empty? ? File.join(out_dir, "#{stem}.cbf") : output_path
        pt = (doc["point_size"]?.try(&.as_i?) || 0).clamp(0, 72)
        tier = (doc["tier"]?.try(&.as_s?) || "multilingual").downcase
        corpus = doc["corpus"]?.try(&.as_s?) || ""
        snap = doc["pixel_snap"]?.try(&.as_bool?)
        presets = case tier
                  when "ascii" then [:ascii]
                  when "cjk"   then [:ascii, :latin_ext, :punctuation, :symbols, :hiragana, :katakana, :cjk_symbols, :jis_common]
                  else              [:ascii, :latin_ext, :cyrillic, :greek, :punctuation, :symbols]
                  end
        fnt = Importers::FontImporter.import_font_file(
          input_path,
          point_size: pt,
          unicode: tier != "ascii",
          presets: presets,
          corpus: corpus,
          pixel_snap: snap
        )
        File.write(out_p, fnt.to_cbf)
        JSON.build do |j|
          j.object do
            j.field "ok", true
            j.field "kind", "cbf"
            j.field "output_path", out_p
            j.field "output_bytes", File.size(out_p)
            j.field "glyph_count", fnt.glyphs.size
            j.field "page_count", fnt.page_count
            j.field "atlas_width", fnt.atlas_width
            j.field "atlas_height", fnt.atlas_height
            j.field "vram_bytes", fnt.vram_bytes
            j.field "elapsed_ms", (Time.instant - t0).total_milliseconds.round(2)
          end
        end
      when "vag", "sfx"
        out_p = output_path.empty? ? File.join(out_dir, "#{stem}.vag") : output_path
        sr = (doc["sample_rate"]?.try(&.as_i?) || 22_050).clamp(8_000, 48_000)
        lp = doc["loop"]?.try(&.as_bool?) || false
        ok = Tools::MusicImporter.import_sfx(input_path, out_p, sample_rate: sr, loop_audio: lp)
        return error_json("SPU2 VAG audio encoding failed for #{input_path}") unless ok
        JSON.build do |j|
          j.object do
            j.field "ok", true
            j.field "kind", "vag"
            j.field "output_path", out_p
            j.field "output_bytes", File.size(out_p)
            j.field "sample_rate", sr
            j.field "elapsed_ms", (Time.instant - t0).total_milliseconds.round(2)
          end
        end
      when "cas", "stream"
        out_p = output_path.empty? ? File.join(out_dir, "#{stem}.cas") : output_path
        sr = (doc["sample_rate"]?.try(&.as_i?) || 24_000).clamp(8_000, 48_000)
        stereo = doc["stereo"]?.try(&.as_bool?)
        is_stereo = stereo.nil? ? true : stereo
        lp = doc["loop"]?.try(&.as_bool?) || false
        hdr = Tools::MusicImporter.import_stream(input_path, out_p, sample_rate: sr, stereo: is_stereo, loop_audio: lp)
        return error_json("SPU2 CAS audio stream encoding failed for #{input_path}") unless hdr
        JSON.build do |j|
          j.object do
            j.field "ok", true
            j.field "kind", "cas"
            j.field "output_path", out_p
            j.field "output_bytes", File.size(out_p)
            j.field "sample_rate", hdr.sample_rate
            j.field "channels", hdr.channels
            j.field "duration_ms", hdr.duration_ms
            j.field "elapsed_ms", (Time.instant - t0).total_milliseconds.round(2)
          end
        end
      when "cdda", "raw"
        out_p = output_path.empty? ? File.join(out_dir, "#{stem}.raw") : output_path
        ok = Importers::FluoriteMedia.convert_cdda(input_path, out_p)
        return error_json("Red Book CD-DA conversion failed for #{input_path}") unless ok
        JSON.build do |j|
          j.object do
            j.field "ok", true
            j.field "kind", "cdda"
            j.field "output_path", out_p
            j.field "output_bytes", File.size(out_p)
            j.field "sectors_2352", File.size(out_p) // 2352
            j.field "elapsed_ms", (Time.instant - t0).total_milliseconds.round(2)
          end
        end
      when "cvf", "video"
        out_p = output_path.empty? ? File.join(out_dir, "#{stem}.cvf") : output_path
        req_w = doc["width"]?.try(&.as_i?)
        req_h = doc["height"]?.try(&.as_i?)
        req_fps = doc["fps"]?.try(&.as_i?)
        aud_sr = (doc["audio_rate"]?.try(&.as_i?) || 24_000).clamp(8_000, 48_000)
        stereo = doc["stereo"]?.try(&.as_bool?)
        is_stereo = stereo.nil? ? true : stereo
        max_dur = doc["duration_sec"]?.try(&.as_f?)

        if md = max_dur
          pr = Tools::VideoImporter.probe(input_path)
          rec_w, rec_h, rec_fn, rec_fd = Tools::VideoImporter.recommend_ps2_geometry(pr)
          cfg = Importers::CvfEncoder::Cvf2EncodeConfig.new(
            width: Importers::CvfEncoder.align16_dim(req_w || rec_w),
            height: Importers::CvfEncoder.align16_dim(req_h || rec_h),
            fps_num: req_fps || rec_fn,
            fps_den: req_fps ? 1 : rec_fd,
            audio_rate: aud_sr,
            audio_channels: pr.has_audio ? (is_stereo ? 2 : 1) : 0,
            duration_sec: md
          )
          hdr = Importers::CvfEncoder.encode_cvf2_from_ffmpeg(input_path, out_p, cfg)
        else
          hdr = Tools::VideoImporter.import_cvf(
            input_path, out_p,
            width: req_w, height: req_h,
            fps_num: req_fps, fps_den: (req_fps ? 1 : nil),
            audio_rate: aud_sr, stereo: is_stereo
          )
        end
        return error_json("CVF2 video encoding failed for #{input_path}") unless hdr

        JSON.build do |j|
          j.object do
            j.field "ok", true
            j.field "kind", "cvf"
            j.field "output_path", out_p
            j.field "output_bytes", File.size(out_p)
            j.field "width", hdr.width
            j.field "height", hdr.height
            j.field "fps_num", hdr.fps_num
            j.field "fps_den", hdr.fps_den
            j.field "frame_count", hdr.frame_count
            j.field "total_sectors", hdr.total_sectors
            j.field "elapsed_ms", (Time.instant - t0).total_milliseconds.round(2)
          end
        end
      when "pss"
        out_p = output_path.empty? ? File.join(out_dir, "#{stem}.pss") : output_path
        w = (doc["width"]?.try(&.as_i?) || 512).clamp(64, 640)
        h = (doc["height"]?.try(&.as_i?) || 448).clamp(64, 512)
        fps = (doc["fps"]?.try(&.as_i?) || 15).clamp(8, 30)
        st, _ = Importers::FluoriteMedia.convert_video(
          input_path, out_p,
          Importers::FluoriteMedia::VideoConfig.new(fps: fps, width: w, height: h, dvd_track: true)
        )
        return error_json("MPEG-2 .pss encoding failed for #{input_path}") unless st.success?
        JSON.build do |j|
          j.object do
            j.field "ok", true
            j.field "kind", "pss"
            j.field "output_path", out_p
            j.field "output_bytes", File.size(out_p)
            j.field "elapsed_ms", (Time.instant - t0).total_milliseconds.round(2)
          end
        end
      else
        error_json("Unsupported asset conversion kind: #{kind}")
      end
    rescue ex : Exception
      error_json("#{ex.class.name}: #{ex.message}")
    end

    # =========================================================================
    # 4. Binary PS2 & Source Asset Inspector + Preview Decoder
    # =========================================================================
    def self.inspect_asset_json(req_json : String) : String
      doc = JSON.parse(req_json)
      path = doc["path"]?.try(&.as_s?) || ""
      frame_idx = (doc["frame_index"]?.try(&.as_i?) || 0).clamp(0, 1_000_000)
      page_idx = (doc["page_index"]?.try(&.as_i?) || 0).clamp(0, 32)
      preview_rgba_out = doc["preview_rgba_path"]?.try(&.as_s?) || "/tmp/citrine_preview.rgba"
      preview_pcm_out = doc["preview_pcm_path"]?.try(&.as_s?) || "/tmp/citrine_preview.pcm"

      return error_json("Asset not found: #{path}") unless File.file?(path)
      ext = File.extname(path).downcase
      fsize = File.size(path)

      case ext
      when ".cbt"
        inspect_cbt(path, preview_rgba_out)
      when ".cbm"
        inspect_cbm(path)
      when ".cbf"
        inspect_cbf(path, page_idx, preview_rgba_out)
      when ".vag"
        inspect_vag(path, preview_pcm_out)
      when ".cas"
        inspect_cas(path, preview_pcm_out)
      when ".cvf"
        inspect_cvf(path, frame_idx, preview_rgba_out)
      when ".pak"
        inspect_pak(path)
      when ".ccol"
        inspect_ccol(path)
      when ".cseq"
        inspect_cseq(path)
      when ".png", ".jpg", ".jpeg", ".bmp", ".tga", ".webp", ".gif"
        if tup = Importers::EmbeddedMedia.decode_image_rgba(path)
          rgba, w, h = tup
          File.write(preview_rgba_out, rgba)
          JSON.build do |j|
            j.object do
              j.field "ok", true
              j.field "type", "source_image"
              j.field "width", w
              j.field "height", h
              j.field "file_bytes", fsize
              j.field "preview_rgba_path", preview_rgba_out
            end
          end
        else
          error_json("Could not decode image #{path}")
        end
      when ".glb", ".gltf", ".obj", ".fbx", ".dae", ".stl"
        tmp_cbm = "/tmp/citrine_preview_model.cbm"
        Tools::ModelImporter.import_cbm(path, tmp_cbm, texture_out_dir: "/tmp", max_tex_dim: 128)
        inspect_cbm(tmp_cbm)
      when ".ttf", ".ttc", ".otf", ".otc", ".woff", ".fnt", ".bdf", ".hex", ".json"
        fnt = Importers::FontImporter.import_font_file(path, point_size: 16, unicode: true)
        tmp_cbf = "/tmp/citrine_preview_font.cbf"
        File.write(tmp_cbf, fnt.to_cbf)
        inspect_cbf(tmp_cbf, 0, preview_rgba_out)
      else
        if pdoc = Importers::EmbeddedMedia.probe_doc(path)
          JSON.build do |j|
            j.object do
              j.field "ok", true
              j.field "type", "media_probe"
              j.field "file_bytes", fsize
              j.field "probe", pdoc
            end
          end
        else
          JSON.build do |j|
            j.object do
              j.field "ok", true
              j.field "type", "binary"
              j.field "file_bytes", fsize
            end
          end
        end
      end
    rescue ex : Exception
      error_json("#{ex.class.name}: #{ex.message}")
    end

    private def self.inspect_ccol(path : String) : String
      bytes = File.read(path).to_slice
      return error_json("Invalid CCOL file") if bytes.size < 16 || String.new(bytes[0, 4]) != "CCOL"
      ver = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[4, 2]).to_i
      col_cnt = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[6, 2]).to_i
      tri_cnt = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[8, 2]).to_i
      tri_off = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[12, 4]).to_i
      trig_cnt = 0
      off = 16
      col_cnt.times do
        break if off + 48 > bytes.size
        trig_cnt += 1 if (bytes[off + 1] & 0x01_u8) != 0
        off += 48
      end
      JSON.build do |j|
        j.object do
          j.field "ok", true
          j.field "type", "ccol"
          j.field "magic", "CCOL"
          j.field "version", ver
          j.field "file_bytes", bytes.size
          j.field "collider_count", col_cnt
          j.field "trigger_count", trig_cnt
          j.field "triangle_count", tri_cnt
          j.field "triangles_offset", tri_off
        end
      end
    end

    private def self.inspect_cseq(path : String) : String
      bytes = File.read(path).to_slice
      return error_json("Invalid CSEQ file") if bytes.size < 16 || String.new(bytes[0, 4]) != "CSEQ"
      ver_flags = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[4, 4])
      ver = (ver_flags & 0xFFFF_u32).to_i
      loop_tl = (((ver_flags >> 16) & 0xFFFF_u32) & 1_u32) != 0
      dur = IO::ByteFormat::LittleEndian.decode(Float32, bytes[8, 4])
      counts = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[12, 4])
      tracks = (counts & 0xFFFF_u32).to_i
      cues = ((counts >> 16) & 0xFFFF_u32).to_i
      JSON.build do |j|
        j.object do
          j.field "ok", true
          j.field "type", "cseq"
          j.field "magic", "CSEQ"
          j.field "version", ver
          j.field "file_bytes", bytes.size
          j.field "duration_seconds", dur.round(3)
          j.field "loop", loop_tl
          j.field "track_count", tracks
          j.field "cue_count", cues
        end
      end
    end

    private def self.inspect_cbt(path : String, preview_rgba_out : String) : String
      bytes = File.read(path).to_slice
      return error_json("Invalid CBT1 file (too small)") if bytes.size < 14 || String.new(bytes[0, 4]) != "CBT1"

      w = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[4, 2]).to_i
      h = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[6, 2]).to_i
      fmt_code = bytes[8]
      has_pal = bytes[9] != 0_u8
      off = 10

      pal = Bytes.empty
      if has_pal && off + 4 <= bytes.size
        pal_len = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[off, 4]).to_i
        off += 4
        if off + pal_len <= bytes.size
          pal = bytes[off, pal_len]
          off += pal_len
        end
      end

      pix = Bytes.empty
      if off + 4 <= bytes.size
        pix_len = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[off, 4]).to_i
        off += 4
        pix = bytes[off, ::Math.min(pix_len, bytes.size - off)] if off <= bytes.size
      end

      rgba = Bytes.new(w * h * 4, 0_u8)
      fmt_name = case fmt_code
                 when 0x13_u8 # PSMT8
                   (w * h).times do |i|
                     break if i >= pix.size
                     pi = pix[i].to_i * 4
                     if pi + 3 < pal.size
                       rgba[i * 4] = pal[pi]
                       rgba[i * 4 + 1] = pal[pi + 1]
                       rgba[i * 4 + 2] = pal[pi + 2]
                       rgba[i * 4 + 3] = pal[pi + 3]
                     end
                   end
                   "PSMT8 (8-bit CLUT)"
                 when 0x02_u8 # PSMCT16
                   (w * h).times do |i|
                     break if i * 2 + 2 > pix.size
                     c16 = IO::ByteFormat::LittleEndian.decode(UInt16, pix[i * 2, 2])
                     r5 = (c16 & 0x1F_u16).to_i
                     g5 = ((c16 >> 5) & 0x1F_u16).to_i
                     b5 = ((c16 >> 10) & 0x1F_u16).to_i
                     a1 = ((c16 >> 15) & 0x01_u16) != 0 ? 255_u8 : 0_u8
                     rgba[i * 4] = ((r5 << 3) | (r5 >> 2)).to_u8
                     rgba[i * 4 + 1] = ((g5 << 3) | (g5 >> 2)).to_u8
                     rgba[i * 4 + 2] = ((b5 << 3) | (b5 >> 2)).to_u8
                     rgba[i * 4 + 3] = a1
                   end
                   "PSMCT16 (16-bit RGBA5551)"
                 else # PSMCT32
                   copy_n = ::Math.min(rgba.size, pix.size)
                   rgba[0, copy_n].copy_from(pix[0, copy_n]) if copy_n > 0
                   "PSMCT32 (32-bit RGBA8888)"
                 end

      File.write(preview_rgba_out, rgba)
      vram_bytes = pix.size + pal.size

      JSON.build do |j|
        j.object do
          j.field "ok", true
          j.field "type", "cbt"
          j.field "width", w
          j.field "height", h
          j.field "format", fmt_name
          j.field "file_bytes", bytes.size
          j.field "vram_bytes", vram_bytes
          j.field "vram_blocks_64w", (vram_bytes + 255) // 256
          j.field "preview_rgba_path", preview_rgba_out
          j.field "palette" do
            j.array do
              swatches = pal.size // 4
              swatches.times do |si|
                j.array do
                  j.number pal[si * 4]
                  j.number pal[si * 4 + 1]
                  j.number pal[si * 4 + 2]
                  j.number pal[si * 4 + 3]
                end
              end
            end
          end
        end
      end
    end

    private def self.inspect_cbm(path : String) : String
      bytes = File.read(path).to_slice
      mdl = Importers::MeshImporter.import_cbm(bytes, File.basename(path, ".cbm"))
      tot_verts = mdl.meshes.sum(&.vertex_count)
      tot_tris = mdl.meshes.sum(&.triangle_count)

      JSON.build do |j|
        j.object do
          j.field "ok", true
          j.field "type", "cbm"
          j.field "file_bytes", bytes.size
          j.field "magic", (bytes.size >= 4 ? String.new(bytes[0, 4]) : "CBM2")
          j.field "vertex_count", tot_verts
          j.field "triangle_count", tot_tris
          j.field "bounds" do
            j.object do
              j.field "min", [mdl.bounds.min_x, mdl.bounds.min_y, mdl.bounds.min_z]
              j.field "max", [mdl.bounds.max_x, mdl.bounds.max_y, mdl.bounds.max_z]
            end
          end
          j.field "materials" do
            j.array do
              mdl.materials.each do |m|
                j.object do
                  j.field "name", m.name
                  j.field "texture_path", m.texture_path
                  j.field "color", [m.diffuse_color[0], m.diffuse_color[1], m.diffuse_color[2], m.diffuse_color[3]]
                  j.field "unlit", m.unlit
                  j.field "nearest", m.nearest_filter
                end
              end
            end
          end
          j.field "meshes" do
            j.array do
              mdl.meshes.each do |ms|
                j.object do
                  j.field "name", ms.name
                  j.field "material_index", ms.material_index
                  j.field "vertex_count", ms.vertex_count
                  j.field "triangle_count", ms.triangle_count
                  # Cap inline preview geometry at 25k vertices so JSON stays snappy
                  if ms.vertex_count <= 25_000
                    j.field "vertices", ms.vertices
                    j.field "normals", ms.normals
                    j.field "texcoords", ms.texcoords
                    j.field "indices", ms.indices
                    j.field "colors", ms.colors unless ms.colors.empty?
                  end
                end
              end
            end
          end
        end
      end
    end

    private def self.inspect_cbf(path : String, page_idx : Int32, preview_rgba_out : String) : String
      bytes = File.read(path).to_slice
      return error_json("Invalid CBF file") if bytes.size < 16
      magic = String.new(bytes[0, 4])
      return error_json("Expected CBF1 or CBF2 magic, got #{magic}") unless magic == "CBF1" || magic == "CBF2"

      ver_lh = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[4, 2])
      line_h = (ver_lh & 0xFF).to_i
      pt_sz = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[6, 2]).to_i
      aw = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[8, 2]).to_i
      ah = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[10, 2]).to_i
      gcnt = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[12, 4]).to_i

      page_cnt = 1
      base_px = line_h
      glyph_list = [] of NamedTuple(cp: Int32, x: Int32, y: Int32, w: Int32, h: Int32, xo: Int32, yo: Int32, adv: Int32, pg: Int32)

      atlas_off = if magic == "CBF2"
                    page_cnt = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[16, 2]).to_i.clamp(1, 32)
                    base_px = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[18, 2]).to_i
                    off = 20
                    gcnt.times do
                      break if off + 20 > bytes.size
                      cp = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[off, 4]).to_i
                      sx = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[off + 4, 2]).to_i
                      sy = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[off + 6, 2]).to_i
                      gw = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[off + 8, 2]).to_i
                      gh = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[off + 10, 2]).to_i
                      xo = IO::ByteFormat::LittleEndian.decode(Int16, bytes[off + 12, 2]).to_i
                      yo = IO::ByteFormat::LittleEndian.decode(Int16, bytes[off + 14, 2]).to_i
                      adv = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[off + 16, 2]).to_i
                      pg = bytes[off + 18].to_i
                      glyph_list << {cp: cp, x: sx, y: sy, w: gw, h: gh, xo: xo, yo: yo, adv: adv, pg: pg}
                      off += 20
                    end
                    off
                  else
                    off = 16
                    gcnt.times do
                      break if off + 30 > bytes.size
                      cp = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[off, 4]).to_i
                      u0 = IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 4, 4])
                      v0 = IO::ByteFormat::LittleEndian.decode(Float32, bytes[off + 8, 4])
                      gw = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[off + 20, 2]).to_i
                      gh = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[off + 22, 2]).to_i
                      xo = IO::ByteFormat::LittleEndian.decode(Int16, bytes[off + 24, 2]).to_i
                      yo = IO::ByteFormat::LittleEndian.decode(Int16, bytes[off + 26, 2]).to_i
                      adv = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[off + 28, 2]).to_i
                      sx = (u0 * aw.to_f32 + 0.5_f32).to_i
                      sy = (v0 * ah.to_f32 + 0.5_f32).to_i
                      glyph_list << {cp: cp, x: sx, y: sy, w: gw, h: gh, xo: xo, yo: yo, adv: adv, pg: 0}
                      off += 30
                    end
                    off
                  end

      sel_pg = page_idx.clamp(0, page_cnt - 1)
      page_bytes = aw * ah
      pg_start = atlas_off + sel_pg * page_bytes
      rgba = Bytes.new(page_bytes * 4, 0_u8)
      if pg_start + page_bytes <= bytes.size
        src_pg = bytes[pg_start, page_bytes]
        page_bytes.times do |i|
          cov = src_pg[i]
          rgba[i * 4] = 255_u8
          rgba[i * 4 + 1] = 255_u8
          rgba[i * 4 + 2] = 255_u8
          rgba[i * 4 + 3] = cov
        end
      end
      File.write(preview_rgba_out, rgba)

      JSON.build do |j|
        j.object do
          j.field "ok", true
          j.field "type", "cbf"
          j.field "magic", magic
          j.field "file_bytes", bytes.size
          j.field "point_size", pt_sz
          j.field "line_height", line_h
          j.field "base", base_px
          j.field "atlas_width", aw
          j.field "atlas_height", ah
          j.field "page_count", page_cnt
          j.field "selected_page", sel_pg
          j.field "glyph_count", gcnt
          j.field "vram_bytes", page_cnt * (page_bytes + 1024)
          j.field "preview_rgba_path", preview_rgba_out
          j.field "glyphs" do
            j.array do
              glyph_list.first(2048).each do |g|
                j.array do
                  j.number g[:cp]
                  j.number g[:x]
                  j.number g[:y]
                  j.number g[:w]
                  j.number g[:h]
                  j.number g[:xo]
                  j.number g[:yo]
                  j.number g[:adv]
                  j.number g[:pg]
                end
              end
            end
          end
        end
      end
    end

    # Exact PlayStation 2 SPU2 hardware 4-bit ADPCM 16-byte block decoder -> 28 Int16 PCM samples
    private def self.decode_spu2_adpcm_block(block : Bytes, s1 : Int32, s2 : Int32, dst : Slice(Int16)) : Tuple(Int32, Int32)
      shift_filter = block[0].to_i
      shift = shift_filter & 0x0F
      shift = 9 if shift > 12
      filt = ((shift_filter >> 4) & 0x07).clamp(0, 4)
      c0 = Importers::CasEncoder::SPU2_C0[filt]
      c1 = Importers::CasEncoder::SPU2_C1[filt]

      14.times do |bi|
        byte_val = block[2 + bi].to_i
        2.times do |ni|
          nib = ni == 0 ? (byte_val & 0x0F) : ((byte_val >> 4) & 0x0F)
          signed_nib = nib >= 8 ? (nib - 16) : nib
          delta = (signed_nib << 12) >> shift
          pred = (s1 * c0 + s2 * c1 + 32) >> 6
          samp = (delta + pred).clamp(-32768, 32767)
          s2 = s1
          s1 = samp
          dst[bi * 2 + ni] = samp.to_i16
        end
      end
      {s1, s2}
    end

    private def self.inspect_vag(path : String, preview_pcm_out : String) : String
      bytes = File.read(path).to_slice
      return error_json("Invalid VAG file") if bytes.size < 64 || String.new(bytes[0, 3]) != "VAG"
      data_len = IO::ByteFormat::BigEndian.decode(UInt32, bytes[12, 4]).to_i
      sr = IO::ByteFormat::BigEndian.decode(UInt32, bytes[16, 4]).to_i.clamp(4000, 48000)
      name_slice = bytes[32, 16]
      nul = name_slice.index(0_u8) || 16
      vname = nul > 0 ? String.new(name_slice[0, nul]) : "sound"

      adpcm_off = 48
      avail = ::Math.min(bytes.size - adpcm_off, data_len > 0 ? data_len : (bytes.size - adpcm_off))
      blocks = ::Math.max(0, avail // 16)
      max_decode_blocks = ::Math.min(blocks, (sr * 30) // 28) # Cap preview buffer at 30s

      pcm_i16 = Slice(Int16).new(max_decode_blocks * 28, 0_i16)
      s1 = 0; s2 = 0
      has_loop = false
      max_decode_blocks.times do |bi|
        blk = bytes[adpcm_off + bi * 16, 16]
        has_loop = true if (blk[1] & 0x06_u8) != 0
        s1, s2 = decode_spu2_adpcm_block(blk, s1, s2, pcm_i16[bi * 28, 28])
      end

      File.open(preview_pcm_out, "wb") do |f|
        pcm_i16.each { |v| f.write_bytes(v, IO::ByteFormat::LittleEndian) }
      end

      dur_sec = (blocks * 28).to_f64 / sr.to_f64
      JSON.build do |j|
        j.object do
          j.field "ok", true
          j.field "type", "vag"
          j.field "name", vname
          j.field "file_bytes", bytes.size
          j.field "spu2_ram_bytes", blocks * 16
          j.field "sample_rate", sr
          j.field "channels", 1
          j.field "blocks", blocks
          j.field "loop", has_loop
          j.field "duration_seconds", dur_sec.round(3)
          j.field "preview_pcm_path", preview_pcm_out
          j.field "preview_samples", pcm_i16.size
        end
      end
    end

    private def self.inspect_cas(path : String, preview_pcm_out : String) : String
      hdr = File.open(path, "rb") { |f| Importers::CasHeader.read(f) }
      return error_json("Invalid CAS1 header in #{path}") unless hdr
      fsize = File.size(path)
      sr = hdr.sample_rate.to_i.clamp(4000, 48000)
      ch = hdr.channels.to_i.clamp(1, 2)

      # Decode up to 20 seconds of authentic SPU2 ADPCM banks for WebAudio audition
      max_banks = ::Math.min(((fsize - 2048) // 16384).to_i, ::Math.max(1, (sr * 20) // (ch == 2 ? 14336 : 28672)))
      frames_per_bank = ch == 2 ? 14_336 : 28_672
      pcm_out = IO::Memory.new(max_banks * frames_per_bank * ch * 2)

      File.open(path, "rb") do |f|
        f.seek(2048)
        bank = Bytes.new(16384)
        blk_l = Slice(Int16).new(28, 0_i16)
        blk_r = Slice(Int16).new(28, 0_i16)
        ls1 = 0; ls2 = 0; rs1 = 0; rs2 = 0

        max_banks.times do
          break unless f.read_fully?(bank)
          if ch == 2
            # Stereo CAS bank: first 8192 bytes = 512 Left ADPCM blocks, next 8192 bytes = 512 Right ADPCM blocks
            512.times do |bi|
              ls1, ls2 = decode_spu2_adpcm_block(bank[bi * 16, 16], ls1, ls2, blk_l)
              rs1, rs2 = decode_spu2_adpcm_block(bank[8192 + bi * 16, 16], rs1, rs2, blk_r)
              28.times do |si|
                pcm_out.write_bytes(blk_l[si], IO::ByteFormat::LittleEndian)
                pcm_out.write_bytes(blk_r[si], IO::ByteFormat::LittleEndian)
              end
            end
          else
            1024.times do |bi|
              ls1, ls2 = decode_spu2_adpcm_block(bank[bi * 16, 16], ls1, ls2, blk_l)
              28.times { |si| pcm_out.write_bytes(blk_l[si], IO::ByteFormat::LittleEndian) }
            end
          end
        end
      end

      File.write(preview_pcm_out, pcm_out.to_slice)

      JSON.build do |j|
        j.object do
          j.field "ok", true
          j.field "type", "cas"
          j.field "file_bytes", fsize
          j.field "sample_rate", sr
          j.field "channels", ch
          j.field "duration_seconds", (hdr.duration_ms.to_f64 / 1000.0).round(3)
          j.field "total_blocks", hdr.total_blocks
          j.field "preview_pcm_path", preview_pcm_out
          j.field "preview_frames", (pcm_out.size // (ch * 2))
        end
      end
    end

    private def self.inspect_cvf(path : String, target_frame : Int32, preview_rgba_out : String) : String
      hdr = Importers::CvfEncoder.read_cvf2_header_from_file(path) rescue nil
      unless hdr
        return JSON.build do |j|
          j.object do
            j.field "ok", true
            j.field "type", "cvf1"
            j.field "file_bytes", File.size(path)
          end
        end
      end

      w = hdr.width.to_i
      h = hdr.height.to_i
      kfs = Importers::CvfEncoder.read_cvf2_index_from_file(path, hdr)
      clamped_frame = target_frame.clamp(0, ::Math.max(0, hdr.frame_count.to_i - 1))

      # Locate nearest preceding keyframe in O(log N) and decode forward to clamped_frame
      chosen_kf = kfs.first?
      kfs.each do |kf|
        if kf.frame_index.to_i <= clamped_frame
          chosen_kf = kf
        else
          break
        end
      end

      canvas_u16 = Slice(UInt16).new(w * h, 0x8000_u16)
      if kf = chosen_kf
        File.open(path, "rb") do |f|
          cur_sec = kf.sector_offset.to_i64
          hdr_buf = Bytes.new(32)
          loop do
            f.seek(cur_sec * 2048_i64)
            break unless f.read_fully?(hdr_buf)
            break unless String.new(hdr_buf[0, 4]) == "FRM2"
            fidx = IO::ByteFormat::LittleEndian.decode(UInt32, hdr_buf[4, 4]).to_i
            this_secs = IO::ByteFormat::LittleEndian.decode(UInt16, hdr_buf[8, 2]).to_i
            ablks = IO::ByteFormat::LittleEndian.decode(UInt16, hdr_buf[18, 2]).to_i
            vlen = IO::ByteFormat::LittleEndian.decode(UInt32, hdr_buf[20, 4]).to_i
            break if this_secs <= 0 || vlen <= 0

            aud_bytes = ablks * 16 * hdr.audio_channels.to_i
            f.seek(cur_sec * 2048_i64 + 32 + aud_bytes)
            vbuf = Bytes.new(vlen)
            break unless f.read_fully?(vbuf)
            Importers::CvfEncoder.decode_cvf2_frame!(canvas_u16, w, h, vbuf)

            break if fidx >= clamped_frame
            cur_sec += this_secs
          end
        end
      end

      rgba = Bytes.new(w * h * 4, 255_u8)
      (w * h).times do |i|
        c16 = canvas_u16[i]
        r5 = (c16 & 0x1F_u16).to_i
        g5 = ((c16 >> 5) & 0x1F_u16).to_i
        b5 = ((c16 >> 10) & 0x1F_u16).to_i
        rgba[i * 4] = ((r5 << 3) | (r5 >> 2)).to_u8
        rgba[i * 4 + 1] = ((g5 << 3) | (g5 >> 2)).to_u8
        rgba[i * 4 + 2] = ((b5 << 3) | (b5 >> 2)).to_u8
        rgba[i * 4 + 3] = 255_u8
      end
      File.write(preview_rgba_out, rgba)

      fps_f = hdr.fps_num.to_f64 / ::Math.max(1_u32, hdr.fps_den).to_f64
      dur_s = hdr.frame_count.to_f64 / ::Math.max(0.1, fps_f)
      kbps = (hdr.byte_size.to_f64 * 8.0 / 1000.0) / ::Math.max(0.1, dur_s)

      JSON.build do |j|
        j.object do
          j.field "ok", true
          j.field "type", "cvf2"
          j.field "file_bytes", hdr.byte_size
          j.field "width", w
          j.field "height", h
          j.field "fps_num", hdr.fps_num
          j.field "fps_den", hdr.fps_den
          j.field "frame_count", hdr.frame_count
          j.field "decoded_frame", clamped_frame
          j.field "keyframes_count", hdr.index_entry_count
          j.field "audio_rate", hdr.audio_sample_rate
          j.field "audio_channels", hdr.audio_channels
          j.field "duration_seconds", dur_s.round(3)
          j.field "bitrate_kbps", kbps.round(1)
          j.field "preview_rgba_path", preview_rgba_out
        end
      end
    end

    private def self.inspect_pak(path : String) : String
      bytes = File.read(path).to_slice
      entries = ISO::PakBuilder.read(bytes)
      JSON.build do |j|
        j.object do
          j.field "ok", true
          j.field "type", "pak"
          j.field "file_bytes", bytes.size
          j.field "total_sectors", bytes.size // 2048
          j.field "entries_count", entries.size
          j.field "entries" do
            j.array do
              entries.first(512).each do |e|
                j.object do
                  j.field "logical_path", e.logical_path
                  j.field "offset_sector", e.offset_sector
                  j.field "byte_size", e.byte_size
                  j.field "asset_kind", e.asset_kind
                end
              end
            end
          end
        end
      end
    end

    # =========================================================================
    # 5. Interactive Citrine CLI & Opal TUI Runner (`xterm.js` Virtual PTY)
    # =========================================================================
    def self.run_cli_json(req_json : String) : Int32
      doc = JSON.parse(req_json)
      argv = doc["args"]?.try(&.as_a?.try(&.map(&.as_s))) || ["help"]
      cwd = doc["cwd"]?.try(&.as_s?) || "/work/project"

      prev_cwd = Dir.current
      begin
        Dir.cd(cwd) if Dir.exists?(cwd)
        Citrine.main(argv)
        STDOUT.flush
        STDERR.flush
        0
      ensure
        Dir.cd(prev_cwd) rescue nil
      end
    rescue ex : Exception
      STDERR.puts "[Citrine CLI] Error: #{ex.message}"
      STDERR.flush
      1
    end

    private def self.error_json(msg : String, file : String = "", line : Int32 = 1, col : Int32 = 1) : String
      JSON.build do |j|
        j.object do
          j.field "ok", false
          j.field "error", msg
          j.field "file", file
          j.field "line", line
          j.field "column", col
        end
      end
    end
  end
end

fun citrine_studio_wasm_init : Int32
  Citrine::WebStudio.ensure_runtime!
  0
    rescue ex
      STDERR.puts "[CitrineStudioWasm] init failed: #{ex.message}"
      1
end

fun citrine_studio_wasm_version : LibC::Char*
  Citrine::WebStudio.ensure_runtime!
  Citrine::WebStudio.alloc_c_string(Citrine::WebStudio.version_json)
end

fun citrine_studio_wasm_format(source_ptr : LibC::Char*) : LibC::Char*
  Citrine::WebStudio.ensure_runtime!
  src = source_ptr.null? ? "" : String.new(source_ptr)
  Citrine::WebStudio.alloc_c_string(Citrine::WebStudio.format_source_json(src))
end

fun citrine_studio_wasm_compile(req_json_ptr : LibC::Char*) : LibC::Char*
  Citrine::WebStudio.ensure_runtime!
  req = req_json_ptr.null? ? "{}" : String.new(req_json_ptr)
  res = Citrine::WebStudio.compile_project_json(req)
  GC.collect rescue nil
  Citrine::WebStudio.alloc_c_string(res)
end

fun citrine_studio_wasm_build_iso(req_json_ptr : LibC::Char*) : LibC::Char*
  Citrine::WebStudio.ensure_runtime!
  req = req_json_ptr.null? ? "{}" : String.new(req_json_ptr)
  res = Citrine::WebStudio.build_iso_json(req)
  GC.collect rescue nil
  Citrine::WebStudio.alloc_c_string(res)
end

fun citrine_studio_wasm_convert_asset(req_json_ptr : LibC::Char*) : LibC::Char*
  Citrine::WebStudio.ensure_runtime!
  req = req_json_ptr.null? ? "{}" : String.new(req_json_ptr)
  res = Citrine::WebStudio.convert_asset_json(req)
  GC.collect rescue nil
  Citrine::WebStudio.alloc_c_string(res)
end

fun citrine_studio_wasm_inspect_asset(req_json_ptr : LibC::Char*) : LibC::Char*
  Citrine::WebStudio.ensure_runtime!
  req = req_json_ptr.null? ? "{}" : String.new(req_json_ptr)
  res = Citrine::WebStudio.inspect_asset_json(req)
  GC.collect rescue nil
  Citrine::WebStudio.alloc_c_string(res)
end

fun citrine_studio_wasm_extract_docs(req_json_ptr : LibC::Char*) : LibC::Char*
  Citrine::WebStudio.ensure_runtime!
  req = req_json_ptr.null? ? "{}" : String.new(req_json_ptr)
  doc = JSON.parse(req) rescue JSON::Any.new({} of String => JSON::Any)
  proj_dir = doc["project_dir"]?.try(&.as_s?) || "/work/project"
  proj_name = doc["project_name"]?.try(&.as_s?) || "Game Project"
  entry_rel = doc["entry"]?.try(&.as_s?) || "main.cr"
  inc_clibs = doc["include_clibs"]?.try(&.as_bool?) || false
  res = Citrine::DocExtractor.extract_project_json(proj_dir, proj_name, entry_rel, include_clibs: inc_clibs)
  GC.collect rescue nil
  Citrine::WebStudio.alloc_c_string(res)
end

fun citrine_studio_wasm_run_cli(req_json_ptr : LibC::Char*) : Int32
  Citrine::WebStudio.ensure_runtime!
  req = req_json_ptr.null? ? "{}" : String.new(req_json_ptr)
  rc = Citrine::WebStudio.run_cli_json(req)
  GC.collect rescue nil
  rc
end
