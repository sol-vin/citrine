require "json"
require "file_utils"
require "../parser/error"
require "../iso/disc_manifest"
require "../tools/context"

module Citrine
  {% if flag?(:wasm32) %}
    lib LibCitrineWasmHost
      fun citrine_wasm_invoke_macro_tool(
        request_json : LibC::Char*,
        out_stdout : LibC::Char**,
        out_stdout_len : LibC::SizeT*,
        out_stderr : LibC::Char**,
        out_stderr_len : LibC::SizeT*,
      ) : LibC::Int
    end
  {% end %}

  # Compiles, caches, and executes user-written compile-time Citrine tools (`{{ run(...) }}` / `Citrine.run_tool`).
  module ToolRunner
    SDK_SRC_DIR = File.expand_path("../..", __DIR__)
    SDK_LIB_DIR = File.expand_path("../lib", SDK_SRC_DIR)

    @@session_counter : UInt64 = 0_u64
    @@active_session_id : String = ""
    @@crystal_base_path : String? = nil
    @@sdk_fingerprint : UInt64? = nil

    def self.reset_session! : String
      @@session_counter &+= 1_u64
      @@active_session_id = "#{Process.pid}_#{Time.utc.to_unix_ms}_#{@@session_counter}"
    end

    def self.current_session_id : String
      @@active_session_id.empty? ? reset_session! : @@active_session_id
    end

    def self.crystal_path_env(project_dir : String? = nil) : String
      base = (@@crystal_base_path ||= begin
        if env_cp = ENV["CRYSTAL_PATH"]?.presence
          env_cp
        else
          {% if flag?(:wasm32) %}
            "/crystal_std"
          {% else %}
            io = IO::Memory.new
            Process.run("crystal", ["env", "CRYSTAL_PATH"], output: io, error: Process::Redirect::Close) rescue nil
            s = io.to_s.strip
            s.empty? ? "lib" : s
          {% end %}
        end
      end)
      sep = {% if flag?(:windows) %} ";" {% else %} ":" {% end %}
      parts = [SDK_SRC_DIR]
      if Dir.exists?(SDK_LIB_DIR)
        Dir.children(SDK_LIB_DIR).sort!.each do |shard_name|
          shard_src = File.join(SDK_LIB_DIR, shard_name, "src")
          parts << shard_src if Dir.exists?(shard_src)
        end
      end
      if pdir = project_dir
        proj_lib = File.join(pdir, "lib")
        if Dir.exists?(proj_lib)
          Dir.children(proj_lib).sort!.each do |shard_name|
            shard_src = File.join(proj_lib, shard_name, "src")
            parts << shard_src if Dir.exists?(shard_src)
          end
        end
      end
      parts << base
      parts.uniq.join(sep)
    end

    def self.resolve_tool_script(
      raw_tool_path : String,
      project_dir : String,
      caller_file : String? = nil,
      macro_def_file : String? = nil,
    ) : String?
      cleaned = raw_tool_path.strip
      return nil if cleaned.empty?

      variants = cleaned.ends_with?(".cr") ? [cleaned] : [cleaned, "#{cleaned}.cr"]
      bases = [] of String
      bases << File.dirname(macro_def_file) if macro_def_file && !macro_def_file.empty?
      bases << File.dirname(caller_file) if caller_file && !caller_file.empty?
      bases << project_dir
      bases << File.join(project_dir, "tools")
      bases.uniq!

      variants.each do |v|
        if Path[v].absolute? && File.file?(v)
          return File.expand_path(v)
        end
        bases.each do |b|
          cand = File.expand_path(v, b)
          return cand if File.file?(cand)
        end
      end
      nil
    end

    # Compiles (with persistent `.citrine/tools/` binary caching) and runs a compile-time tool,
    # ingesting any `CITRINE_TOOL_MANIFEST` directives into `DiscManifest.current` and returning `STDOUT`.
    def self.run(
      raw_tool_path : String,
      args : Array(String),
      project_dir : String,
      caller_file : String? = nil,
      macro_def_file : String? = nil,
      call_node : Crystal::ASTNode? = nil,
      apply_manifest : Bool = true,
    ) : String
      abs_project = File.expand_path(project_dir)
      tool_script = resolve_tool_script(raw_tool_path, abs_project, caller_file, macro_def_file)
      unless tool_script
        loc = call_node.try(&.location)
        raise ParseError.new(
          "Citrine compile-time tool not found: '#{raw_tool_path}' (searched relative to #{abs_project})",
          filename: caller_file,
          line_number: loc.try(&.line_number),
          column_number: loc.try(&.column_number)
        )
      end

      {% if flag?(:wasm32) %}
        cache_dir = File.join(abs_project, ".citrine", "cache")
        Dir.mkdir_p(cache_dir)
        manifest_tmp = File.join(cache_dir, "tool_manifest_#{Random::Secure.hex(6)}.json")

        req_json = JSON.build do |json|
          json.object do
            json.field "tool_script", tool_script
            json.field "args", args
            json.field "project_dir", abs_project
            json.field "caller_file", (caller_file ? File.expand_path(caller_file) : "")
            json.field "caller_dir", (caller_file ? File.dirname(File.expand_path(caller_file)) : abs_project)
            json.field "cache_dir", cache_dir
            json.field "session_id", current_session_id
            json.field "manifest_path", manifest_tmp
          end
        end

        out_ptr = Pointer(LibC::Char).null
        out_len = LibC::SizeT.new(0)
        err_ptr = Pointer(LibC::Char).null
        err_len = LibC::SizeT.new(0)

        begin
          exit_code = LibCitrineWasmHost.citrine_wasm_invoke_macro_tool(
            req_json,
            pointerof(out_ptr),
            pointerof(out_len),
            pointerof(err_ptr),
            pointerof(err_len)
          )

          stdout_str = (!out_ptr.null? && out_len > 0) ? String.new(out_ptr.as(UInt8*), out_len.to_i) : ""
          stderr_str = (!err_ptr.null? && err_len > 0) ? String.new(err_ptr.as(UInt8*), err_len.to_i) : ""
          LibC.free(out_ptr.as(Void*)) unless out_ptr.null?
          LibC.free(err_ptr.as(Void*)) unless err_ptr.null?

          unless stderr_str.empty?
            STDERR.print(stderr_str)
            STDERR.flush
          end

          if exit_code != 0
            loc = call_node.try(&.location)
            raise ParseError.new(
              "Citrine compile-time tool '#{File.basename(tool_script)}' failed (exit #{exit_code}):\n#{stderr_str.strip}",
              filename: caller_file,
              line_number: loc.try(&.line_number),
              column_number: loc.try(&.column_number)
            )
          end

          if apply_manifest && File.exists?(manifest_tmp) && File.size(manifest_tmp) > 2
            payload = Tools::ManifestPayload.from_json(File.read(manifest_tmp))
            ingest_manifest_payload(payload)
          end

          return stdout_str
        ensure
          File.delete(manifest_tmp) if File.exists?(manifest_tmp)
        end
      {% else %}
        exe_path = ensure_compiled_tool(tool_script, abs_project, caller_file, call_node)

        cache_dir = File.join(abs_project, ".citrine", "cache")
        Dir.mkdir_p(cache_dir)
        manifest_tmp = File.join(cache_dir, "tool_manifest_#{Process.pid}_#{Random::Secure.hex(4)}.json")

        env = Hash(String, String).new
        env["CITRINE_PROJECT_DIR"] = abs_project
        env["CITRINE_CALLER_FILE"] = caller_file ? File.expand_path(caller_file) : ""
        env["CITRINE_CALLER_DIR"] = caller_file ? File.dirname(File.expand_path(caller_file)) : abs_project
        env["CITRINE_CACHE_DIR"] = cache_dir
        env["CITRINE_BUILD_SESSION"] = current_session_id
        env["CITRINE_TOOL_MANIFEST"] = manifest_tmp
        env["CITRINE_CLI_BIN"] = Process.executable_path || ""

        out_io = IO::Memory.new
        err_io = IO::Memory.new

        begin
          proc = Process.new(
            exe_path,
            args,
            env: env,
            chdir: abs_project,
            input: Process::Redirect::Close,
            output: Process::Redirect::Pipe,
            error: Process::Redirect::Pipe
          )

          err_done = Channel(Nil).new(1)
          spawn do
            buf = Bytes.new(1024)
            while (n = proc.error.read(buf)) > 0
              slice = buf[0, n]
              err_io.write(slice)
              STDERR.write(slice)
              STDERR.flush
            end
          rescue
          ensure
            err_done.send(nil)
          end

          IO.copy(proc.output, out_io)
          status = proc.wait
          err_done.receive

          unless status.success?
            loc = call_node.try(&.location)
            raise ParseError.new(
              "Citrine compile-time tool '#{File.basename(tool_script)}' failed (exit #{status.exit_code}):\n#{err_io.to_s.strip}",
              filename: caller_file,
              line_number: loc.try(&.line_number),
              column_number: loc.try(&.column_number)
            )
          end

          if apply_manifest && File.exists?(manifest_tmp) && File.size(manifest_tmp) > 2
            payload = Tools::ManifestPayload.from_json(File.read(manifest_tmp))
            ingest_manifest_payload(payload)
          end
        ensure
          File.delete(manifest_tmp) if File.exists?(manifest_tmp)
        end

        out_io.to_s
      {% end %}
    end

    private def self.ingest_manifest_payload(payload : Tools::ManifestPayload) : Nil
      manifest = ISO::DiscManifest.current
      if mt = payload.media_type
        manifest.media_type = (mt == "cd" || mt == "cdrom") ? :cd : :dvd
      end
      if pbd = payload.pack_by_default
        manifest.pack_by_default = pbd
      end
      if dpn = payload.default_pack_name
        manifest.default_pack_name = dpn
      end
      payload.loose_patterns.each do |lp|
        manifest.add_loose_pattern(lp)
      end
      payload.files.each do |fd|
        manifest.add_file(fd.source_path, fd.target_name, fd.metadata)
        if fd.loose
          manifest.add_loose_pattern(fd.target_name)
        elsif zname = fd.zone
          zspec = manifest.ensure_zone(zname)
          zspec.add_place_pattern(fd.target_name)
        end
      end
    end

    {% unless flag?(:wasm32) %}
      private def self.ensure_compiled_tool(
      tool_script : String,
      project_dir : String,
      caller_file : String?,
      call_node : Crystal::ASTNode?,
    ) : String
      tools_bin_dir = File.join(project_dir, ".citrine", "tools")
      Dir.mkdir_p(tools_bin_dir)

      stem = File.basename(tool_script, ".cr").gsub(/[^A-Za-z0-9_\-]/, "_")
      fp = compute_tool_fingerprint(tool_script)
      ext = {% if flag?(:windows) %} ".exe" {% else %} "" {% end %}
      bin_name = "#{stem}_#{fp.to_s(16).rjust(16, '0')}#{ext}"
      bin_path = File.join(tools_bin_dir, bin_name)
      return bin_path if File.exists?(bin_path)

      # Prune stale cached binaries for the same tool stem
      Dir.children(tools_bin_dir).each do |entry|
        if entry.starts_with?("#{stem}_") && entry != bin_name
          File.delete(File.join(tools_bin_dir, entry)) rescue nil
        end
      end

      STDERR.puts "[Citrine Tools] Compiling tool #{File.basename(tool_script)} -> #{bin_name}..."
      err_io = IO::Memory.new
      out_io = IO::Memory.new
      build_env = {"CRYSTAL_PATH" => crystal_path_env(project_dir)}

      tool_src_head = File.open(tool_script, "r") { |f| f.gets_to_end } rescue ""
      want_release = (ENV["CITRINE_TOOL_RELEASE"]? == "1") || tool_src_head.includes?("citrine:release")
      build_args = ["build", tool_script, "-o", bin_path, "--no-debug"]
      build_args << "--release" if want_release

      status = Process.run(
        "crystal",
        build_args,
        env: build_env,
        chdir: project_dir,
        input: Process::Redirect::Close,
        output: out_io,
        error: err_io
      )

      unless status.success? && File.exists?(bin_path)
        loc = call_node.try(&.location)
        raise ParseError.new(
          "Failed to compile Citrine tool '#{tool_script}':\n#{err_io.to_s.strip}\n#{out_io.to_s.strip}",
          filename: caller_file,
          line_number: loc.try(&.line_number),
          column_number: loc.try(&.column_number)
        )
      end

      bin_path
    end
    {% end %}

    private def self.compute_tool_fingerprint(tool_script : String) : UInt64
      h = sdk_importers_fingerprint
      visited = Set(String).new
      queue = [File.expand_path(tool_script)]

      while !queue.empty?
        cur = queue.shift
        next if visited.includes?(cur) || !File.file?(cur)
        visited << cur

        content = File.read(cur)
        cur.each_byte { |b| h = (h ^ b.to_u64) &* 0x100000001B3_u64 }
        content.each_byte { |b| h = (h ^ b.to_u64) &* 0x100000001B3_u64 }

        base_d = File.dirname(cur)
        content.scan(/^\s*require\s+"(\.[^"]+)"/m) do |md|
          rel = md[1]
          cand = rel.ends_with?(".cr") ? File.expand_path(rel, base_d) : File.expand_path("#{rel}.cr", base_d)
          queue << cand if File.file?(cand)
        end
      end
      h
    end

    private def self.sdk_importers_fingerprint : UInt64
      @@sdk_fingerprint ||= begin
        h = 0xCBF29CE484222325_u64
        sdk_glob_dirs = [
          File.join(SDK_SRC_DIR, "citrine", "tools.cr"),
          File.join(SDK_SRC_DIR, "citrine", "tools"),
          File.join(SDK_SRC_DIR, "citrine", "importers"),
        ]
        sdk_glob_dirs.each do |entry|
          if File.file?(entry)
            info = File.info(entry)
            "#{entry}:#{info.size}:#{info.modification_time.to_unix_ms}".each_byte do |b|
              h = (h ^ b.to_u64) &* 0x100000001B3_u64
            end
          elsif Dir.exists?(entry)
            Dir.children(entry).sort!.each do |child|
              full = File.join(entry, child)
              next unless File.file?(full)
              info = File.info(full)
              "#{child}:#{info.size}:#{info.modification_time.to_unix_ms}".each_byte do |b|
                h = (h ^ b.to_u64) &* 0x100000001B3_u64
              end
            end
          end
        end
        h
      end
    end
  end
end
