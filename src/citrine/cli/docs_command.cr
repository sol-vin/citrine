require "json"
require "../web/doc_extractor"

module Citrine
  module CLI
    # `citrine docs` (alias: `citrine doc`)
    #
    # Generates searchable HTML, JSON, or Markdown documentation for a Citrine
    # PlayStation 2 project directly from `Crystal::Parser` (`wants_doc = true`).
    # By default, C `lib` blocks and `fun` bindings/exports are omitted unless
    # annotated with `# :showdoc:`. Passing `--clibs` (or `--include-clibs`)
    # includes all `lib` and `fun` declarations authored in that project while
    # excluding external `lib/` shards and Crystal stdlib `LibC`.
    module DocsCommand
      def self.print_usage
        puts <<-USAGE
        Citrine Project Documentation Generator (`citrine docs`)

        Usage:
          citrine docs [project_dir_or_entry.cr] [options]

        Options:
          --clibs, --include-clibs   Include project-defined C `lib` blocks, C structs/unions, and `fun` bindings/exports
          --no-clibs                 Exclude C `lib`/`fun` declarations unless marked `# :showdoc:` (default)
          -o, --output <dir>         Output directory (default: ./docs)
          -f, --format <fmt>         Output format: html, json, or md (default: html)
          --project-name <name>      Override project display name
          -h, --help                 Show this help message

        Examples:
          citrine docs
          citrine docs --clibs
          citrine docs ./my_ps2_game --clibs -o ./docs
          citrine docs ./my_ps2_game --clibs --format json -o ./docs
        USAGE
      end

      def self.run(args : Array(String))
        include_clibs = false
        out_dir = "docs"
        format = "html"
        explicit_name : String? = nil
        target_arg : String? = nil

        i = 0
        while i < args.size
          arg = args[i]
          case arg
          when "-h", "--help"
            print_usage
            return
          when "--clibs", "--include-clibs"
            include_clibs = true
          when "--no-clibs"
            include_clibs = false
          when "-o", "--output"
            i += 1
            out_dir = args[i]? || abort("Error: #{arg} requires a directory path.")
          when "-f", "--format"
            i += 1
            format = (args[i]? || abort("Error: #{arg} requires a format (html, json, md).")).downcase
          when "--project-name"
            i += 1
            explicit_name = args[i]? || abort("Error: --project-name requires a name.")
          else
            if arg.starts_with?("--output=")
              out_dir = arg["--output=".size..]
            elsif arg.starts_with?("--format=")
              format = arg["--format=".size..].downcase
            elsif arg.starts_with?("--project-name=")
              explicit_name = arg["--project-name=".size..]
            elsif arg.starts_with?("-")
              abort("Error: Unknown option '#{arg}'. Run 'citrine docs --help' for usage.")
            elsif target_arg.nil?
              target_arg = arg
            else
              abort("Error: Unexpected extra argument '#{arg}'.")
            end
          end
          i += 1
        end

        unless {"html", "json", "md", "markdown"}.includes?(format)
          abort("Error: Unsupported format '#{format}' (expected html, json, or md).")
        end

        root_dir, entry_rel = resolve_target(target_arg)
        proj_name = explicit_name || infer_project_name(root_dir)

        bundle = DocExtractor.extract_project(
          project_dir: root_dir,
          project_name: proj_name,
          entry_rel: entry_rel,
          include_clibs: include_clibs
        )

        out_abs = File.expand_path(out_dir)
        Dir.mkdir_p(out_abs)

        case format
        when "json"
          json_path = File.join(out_abs, "docs.json")
          File.write(json_path, bundle.to_pretty_json)
          puts "[Citrine Docs] Wrote JSON documentation: #{json_path}"
        when "md", "markdown"
          md_path = File.join(out_abs, "API.md")
          File.write(md_path, render_markdown(bundle))
          puts "[Citrine Docs] Wrote Markdown documentation: #{md_path}"
        else
          html_path = File.join(out_abs, "index.html")
          json_path = File.join(out_abs, "docs.json")
          nojekyll_path = File.join(out_abs, ".nojekyll")
          File.write(json_path, bundle.to_json)
          File.write(html_path, render_html(bundle))
          File.write(nojekyll_path, "")
          puts "[Citrine Docs] Wrote HTML documentation: #{html_path}"
        end

        lib_cnt = bundle.types.count { |t| t.kind == "lib" }
        crec_cnt = bundle.types.count { |t| t.kind == "cstruct" || t.kind == "cunion" }
        fun_cnt = bundle.types.sum { |t| t.functions.size }
        puts "[Citrine Docs] Summary: #{bundle.types.size} symbol(s) across #{bundle.game_meta.source_files_count} .cr file(s)" \
             "#{include_clibs || lib_cnt > 0 || fun_cnt > 0 ? " (#{lib_cnt} C lib(s), #{crec_cnt} C struct/union(s), #{fun_cnt} fun(s))" : ""}."
        if !include_clibs && bundle.hidden_clib_count > 0
          puts "[Citrine Docs] Tip: #{bundle.hidden_clib_count} project C `lib`/`fun` declaration(s) omitted by default; pass `--clibs` to include them."
        end
      end

      private def self.resolve_target(target_arg : String?) : Tuple(String, String)
        if target = target_arg
          full = File.expand_path(target)
          unless File.exists?(full) || Dir.exists?(full)
            abort("Error: Target path '#{target}' does not exist.")
          end
          if File.file?(full)
            return {File.dirname(full), File.basename(full)}
          else
            return {full, detect_entry_file(full)}
          end
        end

        cwd = File.expand_path(Dir.current)
        {cwd, detect_entry_file(cwd)}
      end

      private def self.detect_entry_file(root_dir : String) : String
        return "main.cr" if File.exists?(File.join(root_dir, "main.cr"))
        return "src/main.cr" if File.exists?(File.join(root_dir, "src", "main.cr"))
        base = File.basename(root_dir)
        cand_shard = "src/#{base}.cr"
        return cand_shard if File.exists?(File.join(root_dir, cand_shard))
        Dir.children(root_dir).sort.each do |child|
          return child if child.ends_with?(".cr") && File.file?(File.join(root_dir, child))
        end
        "main.cr"
      end

      private def self.infer_project_name(root_dir : String) : String
        shard_yml = File.join(root_dir, "shard.yml")
        if File.file?(shard_yml)
          File.each_line(shard_yml) do |line|
            if m = /\Aname:\s*(\S+)/.match(line.strip)
              return m[1].strip.gsub(/^["']|["']$/, "")
            end
          end
        end
        base = File.basename(root_dir)
        (base.empty? || base == "." || base == "/") ? "Citrine Project" : base
      end

      def self.render_markdown(bundle : DocExtractor::ProjectDocsBundle) : String
        String.build do |io|
          io << "# " << bundle.project_name << " — API Reference\n\n"
          unless bundle.overview_markdown.empty?
            io << bundle.overview_markdown << "\n\n---\n\n"
          end

          bundle.types.each do |t|
            io << "## `" << t.full_name << "` (" << t.kind.upcase << ")\n\n"
            io << "- **Source**: `" << t.file << ":" << t.line << "`\n" unless t.file.empty?
            unless t.annotations.empty?
              io << "- **Annotations**: `" << t.annotations.join(" ") << "`\n"
            end
            unless t.superclass.empty?
              label = (t.kind == "alias" || t.kind == "type") ? "Target" : "Superclass"
              io << "- **" << label << "**: `" << t.superclass << "`\n"
            end
            io << "\n"
            unless t.doc.empty?
              io << t.doc << "\n\n"
            end

            unless t.constants.empty?
              io << "### Constants\n\n| Name | Value | Description |\n| --- | --- | --- |\n"
              t.constants.each do |c|
                io << "| `" << c.name << "` | " << (c.value.empty? ? "" : "`#{c.value}`") << " | " << c.doc.gsub('\n', ' ') << " |\n"
              end
              io << "\n"
            end

            unless t.properties.empty?
              io << "### Properties & Fields\n\n| Name | Access | Type | Description |\n| --- | --- | --- | --- |\n"
              t.properties.each do |p|
                io << "| `" << p.name << "` | " << p.access << " | `" << (p.type_name.empty? ? "auto" : p.type_name) << "` | " << p.doc.gsub('\n', ' ') << " |\n"
              end
              io << "\n"
            end

            render_md_methods(io, "Constructors", t.constructors)
            render_md_methods(io, "Class Methods", t.class_methods)
            render_md_methods(io, t.kind == "lib" ? "C Functions (`fun`)" : "C-ABI Functions (`fun`)", t.functions)
            render_md_methods(io, "Instance Methods", t.instance_methods)
            render_md_methods(io, "Macros", t.macros)
          end
        end
      end

      private def self.render_md_methods(io : IO, heading : String, list : Array(DocExtractor::MethodDoc)) : Nil
        return if list.empty?
        io << "### " << heading << "\n\n"
        list.each do |m|
          io << "#### `" << m.signature << "`\n\n"
          io << m.doc << "\n\n" unless m.doc.empty?
        end
      end

      private def self.esc_html(s : String) : String
        s.gsub('&', "&amp;").gsub('<', "&lt;").gsub('>', "&gt;").gsub('"', "&quot;")
      end

      def self.render_html(bundle : DocExtractor::ProjectDocsBundle) : String
        json_payload = bundle.to_json.gsub("</script>", "<\\/script>")
        title_esc = esc_html(bundle.project_name)
        <<-HTML
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1" />
          <title>#{title_esc} — Citrine API Documentation</title>
          <style>
            :root {
              --bg: #0f1117; --panel: #171a23; --border: #282d3e; --text: #e6e9f2;
              --muted: #8f96ab; --accent: #00d084; --code-bg: #11131a; --badge: #232838;
            }
            * { box-sizing: border-box; }
            body { margin: 0; font-family: system-ui, -apple-system, sans-serif; background: var(--bg); color: var(--text); display: flex; height: 100vh; overflow: hidden; }
            aside { width: 300px; background: var(--panel); border-right: 1px solid var(--border); display: flex; flex-direction: column; flex-shrink: 0; }
            .brand { padding: 14px 16px; border-bottom: 1px solid var(--border); }
            .brand h1 { margin: 0; font-size: 16px; color: var(--accent); }
            .brand small { color: var(--muted); font-size: 12px; }
            .search-box { padding: 10px 12px; border-bottom: 1px solid var(--border); }
            .search-box input { width: 100%; padding: 7px 10px; border-radius: 5px; border: 1px solid var(--border); background: var(--code-bg); color: var(--text); font-size: 13px; }
            .nav-list { flex: 1; overflow-y: auto; padding: 6px 0; }
            .nav-item { padding: 7px 14px; cursor: pointer; display: flex; justify-content: space-between; align-items: center; font-size: 13px; gap: 8px; }
            .nav-item:hover { background: rgba(255,255,255,0.04); }
            .nav-item.active { background: rgba(0, 208, 132, 0.14); color: var(--accent); font-weight: 600; }
            .badge { font-family: ui-monospace, monospace; font-size: 10px; padding: 2px 6px; border-radius: 4px; background: var(--badge); color: var(--muted); flex-shrink: 0; }
            main { flex: 1; overflow-y: auto; padding: 28px 36px; max-width: 1080px; }
            h2 { margin: 6px 0 12px; font-size: 24px; }
            h3 { margin: 22px 0 10px; font-size: 15px; text-transform: uppercase; letter-spacing: 0.04em; color: var(--accent); border-bottom: 1px solid var(--border); padding-bottom: 6px; }
            pre, code { font-family: ui-monospace, SFMono-Regular, Consolas, monospace; }
            code { background: var(--code-bg); padding: 2px 5px; border-radius: 4px; font-size: 12.5px; }
            pre { background: var(--code-bg); border: 1px solid var(--border); padding: 12px; border-radius: 6px; overflow-x: auto; }
            .card { background: var(--panel); border: 1px solid var(--border); border-radius: 6px; padding: 12px 14px; margin-bottom: 10px; }
            .sig-row { display: flex; justify-content: space-between; align-items: baseline; gap: 12px; flex-wrap: wrap; }
            .meta { color: var(--muted); font-size: 12px; }
            table { width: 100%; border-collapse: collapse; background: var(--panel); border: 1px solid var(--border); border-radius: 6px; overflow: hidden; font-size: 13px; }
            th, td { text-align: left; padding: 8px 12px; border-bottom: 1px solid var(--border); vertical-align: top; }
            th { background: var(--code-bg); color: var(--muted); font-weight: 600; }
            .ann-list { display: flex; gap: 6px; flex-wrap: wrap; margin-bottom: 8px; }
          </style>
        </head>
        <body>
          <aside>
            <div class="brand">
              <h1>#{title_esc}</h1>
              <small id="doc-stats"></small>
            </div>
            <div class="search-box">
              <input id="q" type="search" placeholder="Filter symbols, funs, methods..." autocomplete="off" />
            </div>
            <div id="nav" class="nav-list"></div>
          </aside>
          <main id="content"></main>
          <script id="citrine-docs-data" type="application/json">#{json_payload}</script>
          <script>
            const BUNDLE = JSON.parse(document.getElementById('citrine-docs-data').textContent);
            const esc = (s) => String(s == null ? '' : s).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;').replace(/"/g,'&quot;');
            const badge = (k) => ({lib:'LIB',cstruct:'CST',cunion:'CUN',type:'TYP',class:'CLS',struct:'STR',module:'MOD',enum:'ENM',record:'REC',alias:'ALS',annotation:'ANN',script:'TOP',toplevel:'TOP'}[k] || String(k||'TYP').slice(0,3).toUpperCase());
            let selected = '__overview__';
            const qEl = document.getElementById('q');
            const navEl = document.getElementById('nav');
            const mainEl = document.getElementById('content');
            document.getElementById('doc-stats').textContent = `${BUNDLE.types.length} symbols • ${BUNDLE.game_meta.source_files_count} files${BUNDLE.include_clibs ? ' • C Libs included' : ''}`;

            function matches(t, q) {
              if (!q) return true;
              const hay = [t.full_name, t.summary, t.doc, ...(t.annotations||[]), ...(t.constants||[]).map(c=>c.name), ...(t.properties||[]).map(p=>p.name), ...(t.constructors||[]).map(m=>m.signature), ...(t.class_methods||[]).map(m=>m.signature), ...(t.functions||[]).map(m=>m.signature), ...(t.instance_methods||[]).map(m=>m.signature), ...(t.macros||[]).map(m=>m.signature)].join(' ').toLowerCase();
              return hay.includes(q);
            }

            function renderMethods(title, list) {
              if (!list || !list.length) return '';
              return `<h3>${esc(title)} (${list.length})</h3>` + list.map(m => `
                <div class="card">
                  <div class="sig-row"><code>${esc(m.signature)}</code><span class="meta">${esc(m.file)}:${m.line}</span></div>
                  ${m.doc ? `<div style="margin-top:8px;white-space:pre-wrap;font-size:13px">${esc(m.doc)}</div>` : ''}
                </div>`).join('');
            }

            function render() {
              const q = qEl.value.trim().toLowerCase();
              const types = (BUNDLE.types || []).filter(t => matches(t, q));
              let nav = `<div class="nav-item ${selected==='__overview__'?'active':''}" data-id="__overview__"><span>★ Overview</span><span class="badge">DOC</span></div>`;
              for (const p of (BUNDLE.pages || [])) {
                if (q && !p.title.toLowerCase().includes(q) && !p.content.toLowerCase().includes(q)) continue;
                nav += `<div class="nav-item ${selected==='page:'+p.id?'active':''}" data-id="page:${esc(p.id)}"><span>${esc(p.title)}</span><span class="badge">MD</span></div>`;
              }
              for (const t of types) {
                nav += `<div class="nav-item ${selected==='type:'+t.full_name?'active':''}" data-id="type:${esc(t.full_name)}"><span style="overflow:hidden;text-overflow:ellipsis">${esc(t.full_name)}</span><span class="badge">${badge(t.kind)}</span></div>`;
              }
              navEl.innerHTML = nav;
              navEl.querySelectorAll('[data-id]').forEach(el => el.onclick = () => { selected = el.dataset.id; render(); mainEl.scrollTop = 0; });

              if (selected.startsWith('type:')) {
                const t = (BUNDLE.types || []).find(x => 'type:'+x.full_name === selected);
                if (t) {
                  const anns = (t.annotations||[]).map(a => `<span class="badge">${esc(a)}</span>`).join('');
                  const consts = (t.constants||[]).length ? `<h3>Constants (${t.constants.length})</h3><table><thead><tr><th>Name</th><th>Value</th><th>Notes</th></tr></thead><tbody>` + t.constants.map(c => `<tr><td><code>${esc(c.name)}</code></td><td>${c.value?`<code>${esc(c.value)}</code>`:''}</td><td>${esc(c.doc)}</td></tr>`).join('') + `</tbody></table>` : '';
                  const props = (t.properties||[]).length ? `<h3>Properties &amp; Fields (${t.properties.length})</h3><table><thead><tr><th>Name</th><th>Type</th><th>Description</th></tr></thead><tbody>` + t.properties.map(p => `<tr><td><code>${esc(p.name)}</code> <span class="meta">(${esc(p.access)})</span></td><td><code>${esc(p.type_name||'auto')}</code></td><td>${esc(p.doc)}</td></tr>`).join('') + `</tbody></table>` : '';
                  mainEl.innerHTML = `
                    <div><span class="badge">${esc(t.kind.toUpperCase())}</span> <span class="meta">${esc(t.file)}:${t.line}</span></div>
                    <h2>${esc(t.full_name)}</h2>
                    ${anns ? `<div class="ann-list">${anns}</div>` : ''}
                    ${t.superclass ? `<div class="meta" style="margin-bottom:10px">${t.kind==='alias'||t.kind==='type'?'Target':'Superclass'}: <code>${esc(t.superclass)}</code></div>` : ''}
                    ${t.doc ? `<pre style="white-space:pre-wrap;font-family:inherit">${esc(t.doc)}</pre>` : ''}
                    ${consts}${props}
                    ${renderMethods('Constructors', t.constructors)}
                    ${renderMethods('Class Methods', t.class_methods)}
                    ${renderMethods(t.kind === 'lib' ? 'C Functions (fun)' : 'C-ABI Exports (fun)', t.functions)}
                    ${renderMethods('Instance Methods', t.instance_methods)}
                    ${renderMethods('Macros', t.macros)}
                  `;
                  return;
                }
              }
              if (selected.startsWith('page:')) {
                const p = (BUNDLE.pages || []).find(x => 'page:'+x.id === selected);
                if (p) {
                  mainEl.innerHTML = `<span class="badge">${esc(p.category)}</span><h2>${esc(p.title)}</h2><pre style="white-space:pre-wrap;font-family:inherit">${esc(p.content)}</pre>`;
                  return;
                }
              }
              const rows = types.map(t => `<tr><td><span class="badge">${badge(t.kind)}</span></td><td><a href="#" data-sel="type:${esc(t.full_name)}" style="color:var(--accent);text-decoration:none"><strong>${esc(t.full_name)}</strong></a><div class="meta">${esc(t.summary || '')}</div></td><td class="meta">${esc(t.file)}:${t.line}</td></tr>`).join('');
              mainEl.innerHTML = `
                <span class="badge">OVERVIEW</span>
                <h2>${esc(BUNDLE.project_name)}</h2>
                ${BUNDLE.overview_markdown ? `<pre style="white-space:pre-wrap;font-family:inherit">${esc(BUNDLE.overview_markdown)}</pre>` : ''}
                <h3>Project Symbols (${types.length})</h3>
                <table><thead><tr><th>Kind</th><th>Symbol</th><th>Source</th></tr></thead><tbody>${rows}</tbody></table>
              `;
              mainEl.querySelectorAll('[data-sel]').forEach(a => a.onclick = (e) => { e.preventDefault(); selected = a.dataset.sel; render(); mainEl.scrollTop = 0; });
            }
            qEl.oninput = render;
            render();
          </script>
        </body>
        </html>
        HTML
      end
    end
  end
end
