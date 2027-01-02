{% unless flag?(:wasm32) %}
  require "http/server"
  require "../debugger/pcsx2_bridge"
  require "../web/doc_extractor"
{% end %}
require "json"
require "uri"

module Citrine
  module CLI
    # `citrine editor` (aliases: `citrine studio`, `citrine web`)
    #
    # Launches a zero-dependency local HTTP server hosting Citrine Web Studio
    # with Cross-Origin Isolation (`COOP` + `COEP`) enabled out of the box so
    # `SharedArrayBuffer` (interactive `citrine ui` Opal TUI & virtual PTY) works
    # immediately on first page load without requiring a service-worker reload.
    #
    # When given a local PlayStation 2 project folder or `.cr` entry file
    # (or run inside a game folder containing `main.cr`), mounts that local
    # project via `/api/local-project` so the Web Studio & live Game Docs Viewer
    # open directly on your game.
    module EditorCommand
      DEFAULT_HOST = "127.0.0.1"
      DEFAULT_PORT = 7900

      TEXT_EXTENSIONS = Set{
        ".cr", ".c", ".h", ".cpp", ".cc", ".cxx", ".hpp", ".hh", ".hxx", ".inl",
        ".yml", ".yaml", ".txt", ".md", ".json", ".fnt", ".bdf", ".hex",
        ".gltf", ".dae", ".obj", ".mtl", ".srt", ".cnf", ".rc", ".xml", ".csv",
      }

      SKIP_DIR_NAMES = Set{
        ".git", ".citrine", ".crystal", ".shards", "lib", "build", "dist",
        "node_modules", "__pycache__", ".vs", ".vscode",
      }

      SKIP_BINARY_EXTENSIONS = Set{
        ".iso", ".elf", ".cbc", ".exe", ".dll", ".pdb", ".a",
      }

      MAX_INLINE_TEXT_BYTES = 512 * 1024

      record MountedProjectConfig,
        root_dir : String,
        entry : String,
        id : String,
        name : String,
        include_clibs : Bool = false

      def self.print_usage
        puts <<-USAGE
        Citrine Web Studio Local Launcher (`citrine editor`)

        Usage:
          citrine editor [project_dir_or_entry.cr] [options]

        Options:
          -p, --port <port>          HTTP port to bind (default: #{DEFAULT_PORT}; use 0 for OS auto-port)
          --host <host>              Host interface to bind (default: #{DEFAULT_HOST})
          --root <dir>               Explicit path to Citrine Web Studio static bundle (`dist/studio` or `web`)
          --bios <file>              Explicit PS2 BIOS file to expose on loopback for the Play tab
          --no-local-bios            Disable automatic local PCSX2 BIOS discovery on loopback
          --clibs, --include-clibs   Include project-defined C `lib` and `fun` symbols in the Docs Viewer
          --no-clibs                 Hide project C `lib`/`fun` symbols by default in Docs Viewer
          --no-open                  Do not automatically open the default web browser
          -h, --help                 Show this help message

        Examples:
          citrine editor
          citrine editor ./my_ps2_game
          citrine editor examples/advanced/08_crystal_vanguard_shmup --port 8080
        USAGE
      end

      {% if flag?(:wasm32) %}
        def self.run(args : Array(String))
          if args.includes?("-h") || args.includes?("--help")
            print_usage
            return
          end
          puts "[Citrine Web Studio] You are already running inside Citrine Web Studio!"
          puts "Click the [ DOCS // CITRINE & GAME ] tab in the right pane to browse Citrine SDK & live Game Docs."
        end
      {% else %}
        def self.run(args : Array(String))
          host = DEFAULT_HOST
          port = DEFAULT_PORT
          open_browser = true
          explicit_studio_root : String? = nil
          explicit_bios_path : String? = nil
          no_local_bios = false
          include_clibs = false
          target_arg : String? = nil

          i = 0
          while i < args.size
            arg = args[i]
            case arg
            when "-h", "--help"
              print_usage
              return
            when "-p", "--port"
              i += 1
              port_str = args[i]? || abort("Error: #{arg} requires a port number.")
              parsed = port_str.to_i?
              if parsed.nil? || parsed < 0 || parsed > 65535
                abort("Error: Invalid port '#{port_str}' (expected 0..65535).")
              end
              port = parsed
            when "--host"
              i += 1
              host = args[i]? || abort("Error: --host requires an address.")
            when "--root"
              i += 1
              explicit_studio_root = args[i]? || abort("Error: --root requires a directory path.")
            when "--bios"
              i += 1
              explicit_bios_path = args[i]? || abort("Error: --bios requires a PS2 BIOS file path.")
            when "--no-local-bios"
              no_local_bios = true
            when "--clibs", "--include-clibs"
              include_clibs = true
            when "--no-clibs"
              include_clibs = false
            when "--no-open"
              open_browser = false
            else
              if arg.starts_with?("-")
                abort("Error: Unknown option '#{arg}'. Run 'citrine editor --help' for usage.")
              elsif target_arg.nil?
                target_arg = arg
              else
                abort("Error: Unexpected extra argument '#{arg}'.")
              end
            end
            i += 1
          end

          studio_root = resolve_studio_root(explicit_studio_root)
          mounted = resolve_mounted_project(target_arg, include_clibs)
          is_loopback = loopback_host?(host)
          local_bios = resolve_local_bios(explicit_bios_path, no_local_bios, is_loopback)

          studio_root_norm = normalize_dir_prefix(studio_root)

          server = HTTP::Server.new do |ctx|
            apply_coi_headers(ctx.response)
            handle_request(ctx, studio_root, studio_root_norm, mounted, local_bios, is_loopback)
          end

          bound = server.bind_tcp(host, port)
          actual_port = bound.port
          browser_host = (host == "0.0.0.0" || host == "::") ? "127.0.0.1" : host
          url = "http://#{browser_host}:#{actual_port}/"

          puts "================================================================"
          puts "  CITRINE WEB STUDIO // Local PlayStation 2 Web IDE & Docs"
          puts "================================================================"
          puts "  URL:         #{url}"
          puts "  Studio Root: #{studio_root}"
          puts "  Isolation:   COOP=same-origin | COEP=require-corp (SAB ready)"
          if mp = mounted
            puts "  Game Mount:  #{mp.root_dir} (entry: #{mp.entry})"
          else
            puts "  Game Mount:  (none — serving all 24 SDK examples & browser workspace)"
          end
          if bp = local_bios
            puts "  Local BIOS:  #{File.basename(bp)} (loopback Play tab ready)"
          elsif !is_loopback
            puts "  Local BIOS:  (disabled on non-loopback host #{host})"
          else
            puts "  Local BIOS:  (none found — user can drop BIOS in Play tab)"
          end
          puts "----------------------------------------------------------------"
          puts "  Press Ctrl+C to stop the local Citrine Web Studio server."
          puts "================================================================"
          STDOUT.flush

          if open_browser
            spawn do
              sleep 120.milliseconds
              launch_default_browser(url)
            end
          end

          {% unless flag?(:win32) %}
            Signal::INT.trap do
              puts "\nShutting down Citrine Web Studio server..."
              server.close
              exit(0)
            end
          {% end %}

          server.listen
        end

        private def self.apply_coi_headers(response : HTTP::Server::Response) : Nil
          response.headers["Cross-Origin-Opener-Policy"] = "same-origin"
          response.headers["Cross-Origin-Embedder-Policy"] = "require-corp"
          response.headers["Cross-Origin-Resource-Policy"] = "same-origin"
          response.headers["Cache-Control"] = "no-cache"
        end

        private def self.resolve_studio_root(explicit_root : String?) : String
          if exp = explicit_root
            full = File.expand_path(exp)
            unless Dir.exists?(full) && File.exists?(File.join(full, "index.html"))
              abort("Error: Studio root '#{full}' does not contain index.html.")
            end
            return full
          end

          candidates = [] of String
          if exe = Process.executable_path
            exe_dir = File.dirname(exe)
            repo_from_bin = File.expand_path("..", exe_dir)
            candidates << File.join(repo_from_bin, "dist", "studio")
            candidates << File.join(repo_from_bin, "web")
            candidates << File.join(exe_dir, "studio")
            candidates << File.join(exe_dir, "web")
          end
          cwd = Dir.current
          candidates << File.join(cwd, "dist", "studio")
          candidates << File.join(cwd, "web")

          # Prefer a bundle where the compiled WebAssembly toolchain is ready
          candidates.uniq.each do |cand|
            if Dir.exists?(cand) &&
               File.exists?(File.join(cand, "index.html")) &&
               File.exists?(File.join(cand, "wasm", "citrine_studio.wasm.gz"))
              return File.expand_path(cand)
            end
          end

          candidates.uniq.each do |cand|
            if Dir.exists?(cand) && File.exists?(File.join(cand, "index.html"))
              return File.expand_path(cand)
            end
          end

          abort(
            "Error: Could not locate Citrine Web Studio bundle (dist/studio or web).\n" \
            "Build it first with:\n" \
            "  Windows: powershell -ExecutionPolicy Bypass -File scripts/build_web.ps1\n" \
            "  Linux/macOS: ./scripts/build_web.sh"
          )
        end

        private def self.resolve_mounted_project(target_arg : String?, include_clibs : Bool = false) : MountedProjectConfig?
          if target = target_arg
            full = File.expand_path(target)
            unless File.exists?(full) || Dir.exists?(full)
              abort("Error: Project path '#{target}' does not exist.")
            end
            if File.file?(full)
              root_dir = File.dirname(full)
              entry = File.basename(full)
            else
              root_dir = full
              entry = detect_entry_file(root_dir)
            end
            return make_mounted_config(root_dir, entry, include_clibs)
          end

          # Auto-mount current working directory if it looks like a standalone Citrine game
          cwd = File.expand_path(Dir.current)
          is_sdk_repo = File.exists?(File.join(cwd, "src", "citrine.cr")) && Dir.exists?(File.join(cwd, "examples"))
          if !is_sdk_repo && (File.exists?(File.join(cwd, "main.cr")) || File.exists?(File.join(cwd, "src", "main.cr")))
            return make_mounted_config(cwd, detect_entry_file(cwd), include_clibs)
          end

          nil
        end

        private def self.detect_entry_file(root_dir : String) : String
          return "main.cr" if File.exists?(File.join(root_dir, "main.cr"))
          return "src/main.cr" if File.exists?(File.join(root_dir, "src", "main.cr"))
          Dir.children(root_dir).sort.each do |child|
            return child if child.ends_with?(".cr") && File.file?(File.join(root_dir, child))
          end
          "main.cr"
        end

        private def self.make_mounted_config(root_dir : String, entry : String, include_clibs : Bool = false) : MountedProjectConfig
          base_name = File.basename(root_dir)
          base_name = "Local PS2 Project" if base_name.empty? || base_name == "." || base_name == "/"
          slug = base_name.downcase.gsub(/[^a-z0-9_-]+/, "_").gsub(/^_+|_+$/, "")
          slug = "game" if slug.empty?
          MountedProjectConfig.new(
            root_dir: root_dir,
            entry: entry.tr("\\", "/"),
            id: "local_#{slug}",
            name: "#{base_name} (Local)",
            include_clibs: include_clibs
          )
        end

        def self.loopback_host?(host : String) : Bool
          clean = host.strip.downcase
          clean == "127.0.0.1" || clean == "localhost" || clean == "::1" || clean == "[::1]"
        end

        private def self.loopback_remote?(ctx : HTTP::Server::Context) : Bool
          addr = ctx.request.remote_address
          return true unless addr
          s = addr.to_s.downcase
          s.starts_with?("127.0.0.1:") || s == "127.0.0.1" || s.starts_with?("[::1]:") || s == "::1"
        end

        private def self.resolve_local_bios(explicit_bios : String?, no_local_bios : Bool, is_loopback : Bool) : String?
          return nil if no_local_bios
          if exp = explicit_bios
            full = File.expand_path(exp)
            unless Debugger::Pcsx2Bridge.valid_ps2_bios_file?(full)
              abort("Error: --bios file '#{full}' does not exist or is not a valid 4 MB PlayStation 2 BIOS.")
            end
            unless is_loopback
              abort("Error: --bios cannot be served when --host is bound to a non-loopback address ('--host 127.0.0.1' required).")
            end
            return full
          end
          return nil unless is_loopback
          Debugger::Pcsx2Bridge.new.find_bios_file
        end

        def self.handle_request(
          ctx : HTTP::Server::Context,
          studio_root : String,
          studio_root_norm : String,
          mounted : MountedProjectConfig?,
          local_bios : String? = nil,
          is_loopback : Bool = true,
        ) : Nil
          method = ctx.request.method
          raw_path = URI.decode(ctx.request.path)

          # Strip optional `/studio` mount prefix so `/studio/...` and `/...` behave identically
          rel_path = if raw_path == "/studio" || raw_path == "/studio/"
                       "/"
                     elsif raw_path.starts_with?("/studio/")
                       raw_path["/studio".size..]
                     else
                       raw_path
                     end

          case rel_path
          when "/api/local-project"
            serve_local_project_manifest(ctx, mounted)
            return
          when "/api/local-project/docs"
            serve_local_project_docs(ctx, mounted)
            return
          when "/api/local-project/file"
            serve_local_project_file(ctx, mounted)
            return
          when "/api/local-project/save"
            handle_local_project_save(ctx, mounted)
            return
          when "/api/local-bios/info"
            serve_local_bios_info(ctx, local_bios, is_loopback)
            return
          when "/api/local-bios/data"
            serve_local_bios_data(ctx, local_bios, is_loopback)
            return
          end

          unless method == "GET" || method == "HEAD"
            respond_json(ctx, 405, {ok: false, error: "Method Not Allowed"})
            return
          end

          # Null-byte or explicit `..` segment guard before path expansion
          if rel_path.includes?('\0') || has_parent_traversal?(rel_path)
            respond_json(ctx, 403, {ok: false, error: "Forbidden path"})
            return
          end

          clean_rel = rel_path.lstrip('/')
          clean_rel = "index.html" if clean_rel.empty?

          disk_path = File.expand_path(clean_rel, studio_root)
          unless path_within_root?(disk_path, studio_root_norm)
            respond_json(ctx, 403, {ok: false, error: "Forbidden path"})
            return
          end

          if Dir.exists?(disk_path)
            disk_path = File.join(disk_path, "index.html")
          end

          unless File.file?(disk_path)
            ctx.response.status_code = 404
            ctx.response.content_type = "text/plain; charset=utf-8"
            ctx.response.print("404 Not Found: #{rel_path}") unless method == "HEAD"
            return
          end

          serve_file_with_range(ctx, disk_path, method)
        end

        private def self.serve_local_bios_info(
          ctx : HTTP::Server::Context,
          local_bios : String?,
          is_loopback : Bool,
        ) : Nil
          unless ctx.request.method == "GET"
            respond_json(ctx, 405, {ok: false, error: "Method Not Allowed"})
            return
          end
          unless is_loopback && loopback_remote?(ctx)
            respond_json(ctx, 403, {ok: false, available: false, error: "Local BIOS discovery is restricted to loopback"})
            return
          end
          if (bp = local_bios) && File.file?(bp)
            respond_json(ctx, 200, {
              ok:        true,
              available: true,
              filename:  File.basename(bp),
              size:      File.size(bp),
            })
          else
            respond_json(ctx, 200, {ok: true, available: false})
          end
        end

        private def self.serve_local_bios_data(
          ctx : HTTP::Server::Context,
          local_bios : String?,
          is_loopback : Bool,
        ) : Nil
          method = ctx.request.method
          unless method == "GET" || method == "HEAD"
            respond_json(ctx, 405, {ok: false, error: "Method Not Allowed"})
            return
          end
          unless is_loopback && loopback_remote?(ctx)
            respond_json(ctx, 403, {ok: false, error: "Local BIOS endpoint is restricted to loopback"})
            return
          end
          unless (bp = local_bios) && File.file?(bp)
            respond_json(ctx, 404, {ok: false, error: "No local PS2 BIOS available"})
            return
          end
          ctx.response.headers["Cache-Control"] = "no-store"
          serve_file_with_range(ctx, bp, method)
        end

        private def self.serve_file_with_range(ctx : HTTP::Server::Context, disk_path : String, method : String) : Nil
          total_size = File.size(disk_path).to_i64
          ctx.response.content_type = mime_type_for(disk_path)
          ctx.response.headers["Accept-Ranges"] = "bytes"

          if (range_hdr = ctx.request.headers["Range"]?) && range_hdr.starts_with?("bytes=") && total_size > 0
            spec = range_hdr["bytes=".size..].split(',').first.strip
            parts = spec.split('-', 2)
            if parts.size == 2
              start_pos : Int64? = nil
              end_pos : Int64? = nil
              if parts[0].empty?
                if suffix = parts[1].to_i64?
                  if suffix > 0
                    start_pos = ::Math.max(0_i64, total_size - suffix)
                    end_pos = total_size - 1
                  end
                end
              else
                if s = parts[0].to_i64?
                  e = parts[1].empty? ? (total_size - 1) : parts[1].to_i64?
                  if e && s >= 0 && e >= s && s < total_size
                    start_pos = s
                    end_pos = ::Math.min(e, total_size - 1)
                  end
                end
              end

              if (s = start_pos) && (e = end_pos)
                len = e - s + 1
                ctx.response.status_code = 206
                ctx.response.headers["Content-Range"] = "bytes #{s}-#{e}/#{total_size}"
                ctx.response.content_length = len
                return if method == "HEAD"
                File.open(disk_path, "rb") do |io|
                  io.seek(s)
                  IO.copy(io, ctx.response, len)
                end
                return
              else
                ctx.response.status_code = 416
                ctx.response.headers["Content-Range"] = "bytes */#{total_size}"
                ctx.response.content_length = 0
                return
              end
            end
          end

          ctx.response.status_code = 200
          ctx.response.content_length = total_size
          return if method == "HEAD"
          File.open(disk_path, "rb") do |io|
            IO.copy(io, ctx.response)
          end
        end

        private def self.serve_local_project_manifest(
          ctx : HTTP::Server::Context,
          mounted : MountedProjectConfig?,
        ) : Nil
          unless ctx.request.method == "GET"
            respond_json(ctx, 405, {ok: false, error: "Method Not Allowed"})
            return
          end

          if mp = mounted
            text_files = {} of String => String
            binary_assets = [] of NamedTuple(path: String, size: Int64)
            scan_project_dir(mp.root_dir, "", text_files, binary_assets)

            ctx.response.status_code = 200
            ctx.response.content_type = "application/json; charset=utf-8"
            JSON.build(ctx.response) do |json|
              json.object do
                json.field "ok", true
                json.field "enabled", true
                json.field "id", mp.id
                json.field "name", mp.name
                json.field "root_path", mp.root_dir
                json.field "entry", mp.entry
                json.field "includeClibs", mp.include_clibs
                json.field "textFiles" do
                  json.object do
                    text_files.keys.sort!.each do |k|
                      json.field k, text_files[k]
                    end
                  end
                end
                json.field "binaryAssets" do
                  json.array do
                    binary_assets.sort_by! { |b| b[:path] }.each do |b|
                      json.object do
                        json.field "path", b[:path]
                        json.field "size", b[:size]
                      end
                    end
                  end
                end
              end
            end
          else
            respond_json(ctx, 200, {ok: true, enabled: false})
          end
        end

        private def self.serve_local_project_docs(
          ctx : HTTP::Server::Context,
          mounted : MountedProjectConfig?,
        ) : Nil
          unless ctx.request.method == "GET"
            respond_json(ctx, 405, {ok: false, error: "Method Not Allowed"})
            return
          end

          mp = mounted
          unless mp
            respond_json(ctx, 404, {ok: false, error: "No local project mounted"})
            return
          end

          clibs_param = ctx.request.query_params["clibs"]?
          inc_clibs = case clibs_param.try(&.downcase)
                      when "1", "true", "yes" then true
                      when "0", "false", "no" then false
                      else                         mp.include_clibs
                      end

          ctx.response.status_code = 200
          ctx.response.content_type = "application/json; charset=utf-8"
          ctx.response.print(
            DocExtractor.extract_project_json(
              project_dir: mp.root_dir,
              project_name: mp.name,
              entry_rel: mp.entry,
              include_clibs: inc_clibs
            )
          )
        end

        private def self.scan_project_dir(
          abs_dir : String,
          rel_prefix : String,
          text_files : Hash(String, String),
          binary_assets : Array(NamedTuple(path: String, size: Int64)),
        ) : Nil
          return unless Dir.exists?(abs_dir)
          Dir.children(abs_dir).sort.each do |entry|
            next if entry == ".DS_Store" || entry == "Thumbs.db"
            full = File.join(abs_dir, entry)
            rel = rel_prefix.empty? ? entry : "#{rel_prefix}/#{entry}"

            if File.directory?(full)
              next if SKIP_DIR_NAMES.includes?(entry)
              scan_project_dir(full, rel, text_files, binary_assets)
            elsif File.file?(full)
              ext = File.extname(entry).downcase
              next if SKIP_BINARY_EXTENSIONS.includes?(ext)
              sz = File.size(full).to_i64
              if is_text_extension?(entry, ext) && sz <= MAX_INLINE_TEXT_BYTES
                bytes = File.read(full)
                if bytes.valid_encoding? && !bytes.includes?('\0')
                  text_files[rel] = bytes
                  next
                end
              end
              binary_assets << {path: rel, size: sz}
            end
          end
        end

        private def self.is_text_extension?(filename : String, ext : String) : Bool
          return true if ext.empty? && (filename == "Makefile" || filename == "LICENSE")
          TEXT_EXTENSIONS.includes?(ext)
        end

        private def self.serve_local_project_file(
          ctx : HTTP::Server::Context,
          mounted : MountedProjectConfig?,
        ) : Nil
          unless ctx.request.method == "GET" || ctx.request.method == "HEAD"
            respond_json(ctx, 405, {ok: false, error: "Method Not Allowed"})
            return
          end

          mp = mounted
          unless mp
            respond_json(ctx, 404, {ok: false, error: "No local project mounted"})
            return
          end

          rel_param = ctx.request.query_params["path"]? || ""
          if rel_param.empty? || rel_param.includes?('\0') || has_parent_traversal?(rel_param)
            respond_json(ctx, 403, {ok: false, error: "Invalid or forbidden asset path"})
            return
          end

          root_norm = normalize_dir_prefix(mp.root_dir)
          full_path = File.expand_path(rel_param.lstrip('/'), mp.root_dir)
          unless path_within_root?(full_path, root_norm)
            respond_json(ctx, 403, {ok: false, error: "Path escapes project directory"})
            return
          end

          unless File.file?(full_path)
            respond_json(ctx, 404, {ok: false, error: "Asset not found: #{rel_param}"})
            return
          end

          ctx.response.status_code = 200
          ctx.response.content_type = mime_type_for(full_path)
          ctx.response.content_length = File.size(full_path)
          return if ctx.request.method == "HEAD"

          File.open(full_path, "rb") do |io|
            IO.copy(io, ctx.response)
          end
        end

        private def self.handle_local_project_save(
          ctx : HTTP::Server::Context,
          mounted : MountedProjectConfig?,
        ) : Nil
          unless ctx.request.method == "POST"
            respond_json(ctx, 405, {ok: false, error: "Method Not Allowed"})
            return
          end

          mp = mounted
          unless mp
            respond_json(ctx, 404, {ok: false, error: "No local project mounted"})
            return
          end

          body_str = ctx.request.body.try(&.gets_to_end) || ""
          parsed = JSON.parse(body_str)
          tf = parsed["textFiles"]?.try(&.as_h?)
          unless tf
            respond_json(ctx, 400, {ok: false, error: "Expected JSON body with textFiles map"})
            return
          end

          root_norm = normalize_dir_prefix(mp.root_dir)
          pending_writes = [] of Tuple(String, String)

          tf.each do |rel_key, val_any|
            content = val_any.as_s?
            next unless content
            if rel_key.empty? || rel_key.includes?('\0') || has_parent_traversal?(rel_key)
              respond_json(ctx, 403, {ok: false, error: "Forbidden file path: #{rel_key}"})
              return
            end
            dest = File.expand_path(rel_key.lstrip('/'), mp.root_dir)
            unless path_within_root?(dest, root_norm)
              respond_json(ctx, 403, {ok: false, error: "File path escapes project root: #{rel_key}"})
              return
            end
            pending_writes << {dest, content}
          end

          pending_writes.each do |(dest, content)|
            Dir.mkdir_p(File.dirname(dest))
            File.write(dest, content)
          end

          respond_json(ctx, 200, {ok: true, written: pending_writes.size})
        rescue ex
          respond_json(ctx, 400, {ok: false, error: ex.message || "Invalid save payload"})
        end

        private def self.has_parent_traversal?(raw : String) : Bool
          normalized = raw.tr("\\", "/")
          return true if normalized.includes?(":")
          normalized.split('/').any? { |seg| seg == ".." }
        end

        private def self.normalize_dir_prefix(dir_path : String) : String
          norm = File.expand_path(dir_path).tr("\\", "/").rstrip('/')
          {% if flag?(:win32) %}
            norm = norm.downcase
          {% end %}
          norm + "/"
        end

        private def self.path_within_root?(candidate_path : String, root_prefix : String) : Bool
          norm = File.expand_path(candidate_path).tr("\\", "/")
          {% if flag?(:win32) %}
            norm = norm.downcase
          {% end %}
          return true if (norm + "/") == root_prefix
          norm.starts_with?(root_prefix)
        end

        private def self.mime_type_for(path : String) : String
          ext = File.extname(path).downcase
          case ext
          when ".html", ".htm" then "text/html; charset=utf-8"
          when ".js", ".mjs"   then "text/javascript; charset=utf-8"
          when ".css"          then "text/css; charset=utf-8"
          when ".json"         then "application/json; charset=utf-8"
          when ".wasm"         then "application/wasm"
          when ".gz"           then "application/gzip"
          when ".svg"          then "image/svg+xml"
          when ".png"          then "image/png"
          when ".jpg", ".jpeg" then "image/jpeg"
          when ".webp"         then "image/webp"
          when ".ico"          then "image/x-icon"
          when ".woff"         then "font/woff"
          when ".woff2"        then "font/woff2"
          when ".ttf"          then "font/ttf"
          when ".otf"          then "font/otf"
          when ".txt", ".md", ".cr", ".c", ".h", ".cpp", ".cc", ".cxx", ".hpp", ".hh", ".hxx", ".inl", ".yml", ".yaml"
            "text/plain; charset=utf-8"
          else
            "application/octet-stream"
          end
        end

        private def self.respond_json(ctx : HTTP::Server::Context, status : Int32, payload) : Nil
          ctx.response.status_code = status
          ctx.response.content_type = "application/json; charset=utf-8"
          payload.to_json(ctx.response)
        end

        private def self.launch_default_browser(url : String) : Nil
          {% if flag?(:win32) %}
            Process.run("cmd", ["/c", "start", "", url])
          {% elsif flag?(:darwin) %}
            Process.run("open", [url])
          {% else %}
            Process.run("xdg-open", [url])
          {% end %}
        rescue
          # Headless / SSH environment without a GUI browser — ignore cleanly
        end
      {% end %}
    end
  end
end
