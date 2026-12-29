require "../importers/fluorite_media"
require "../tools/video_importer"
require "../tools/model_importer"
require "../tools/font_importer"

module Citrine
  module CLI
    class ImportCommand
      def self.run(args : Array(String))
        if args.empty? || args.includes?("-h") || args.includes?("--help")
          print_help
          return
        end

        sub = args[0]
        case sub
        when "video"
          run_video(args[1..])
        when "cdda", "cd-audio"
          run_cdda(args[1..])
        when "stream", "cas", "music"
          run_stream(args[1..])
        when "audio", "sound"
          run_audio(args[1..])
        when "texture", "image"
          run_texture(args[1..])
        when "font"
          run_font(args[1..])
        when "model", "mesh"
          run_model(args[1..])
        when "auto", "batch"
          run_auto(args[1..])
        when "probe", "info"
          run_probe(args[1..])
        else
          # If first arg is a file, auto-detect type
          if File.exists?(sub)
            run_single_file(sub, args[1..])
          else
            puts "Unknown import target: '#{sub}'. Run 'citrine import --help' for usage."
          end
        end
      end

      def self.print_help
        puts <<-HELP
        Citrine Media Importer (powered by Fluorite & FFmpeg)
        Transcodes and optimizes video, audio, and images for PlayStation 2 hardware.

        Usage:
          citrine import <type> <input_file> [options]
          citrine import auto <media_dir> [-o <output_dir>]
          citrine import probe <media_file>

        Subcommands:
          video <file>    Transcode video to PS2 CVF2 (.cvf), CVF1 (--cvf1), or IPU MPEG-2 (.pss)
          stream <file>   Transcode music/audio to optical SPU2 ADPCM stream (.cas)
          cdda <file>     Transcode audio to Red Book CD-DA raw sector stream (.raw / 2352B)
          audio <file>    Transcode audio to Sony SPU2 4-bit ADPCM (.vag) or CD-DA (--cdda)
          texture <file>  Convert image to GS texture (.cbt: CLUT4, CLUT8, or RGBA32)
          font <file>     Rasterize TTF/TTC/OTF/WOFF/FNT/BDF/HEX/JSON/PNG font to .cbf
          model <file>    Convert GLB/GLTF/OBJ/FBX/DAE/STL 3D model to CBM2 (.cbm + .cbt)
          auto <dir>      Batch convert an entire folder of assets
          probe <file>    Display details of a media, 3D model, font, or Citrine binary file

        Video Options:
          -o <path>             Output path (default: <basename>.cvf)
          --fps <auto|rate>     Framerate (default: auto rational FPS up to 25 fps)
          --resolution <w>x<h>  Target resolution (default: auto aspect-aware PS2 canvas)
          --audio-rate <hz>     Audio ADPCM sample rate in Hz (default: 24000)
          --mono / --stereo     Audio channels for CVF2 (default: stereo)
          --max-mb <mb>         DVD size budget in MB for CVF2 rate control (default: 3950)
          --quality <preset>    CVF2 quality: auto, ultra, high, balanced, dvd_film
          --subtitles           Extract embedded/sidecar subtitles to .csub alongside .cvf
          --verify              Verify CVF2 PSNR, A/V sync drift, & keyframe seek chain
          --cvf1                Export legacy CVF1 (PSMT8 + mono ADPCM) instead of CVF2
          --pss / --bitrate <r> Export legacy MPEG-2 Program Stream (.pss) + --dvd-track

        Audio Options:
          -o <path>             Output path (default: <basename>.vag or <basename>.raw)
          --rate <hz>           Sample rate in Hz: 22050 (default) or 44100
          --loop                Set SPU2 hardware loop repeat flags
          --cdda                Transcode as Red Book CD-DA 16-bit stereo sectors (2,352 bytes)
          --duration <sec>      Optional audio duration limit in seconds

        Texture Options:
          -o <path>             Output path (default: <basename>.cbt)
          --clut <4|8>          CLUT palette depth: 8-bit (256 colors) or 4-bit (16 colors)
          --size <w>x<h>        Target dimensions (e.g. 256x256)
        HELP
      end

      private def self.run_video(args : Array(String))
        input = args.reject(&.starts_with?("-")).first?
        unless input && File.exists?(input)
          puts "Error: Input video file not found."
          return
        end

        out_path = extract_opt(args, "-o") || "#{File.basename(input, File.extname(input))}.cvf"
        fps_opt = extract_opt(args, "--fps")
        res_str = extract_opt(args, "--resolution")
        bitrate = extract_opt(args, "--bitrate") || "2000k"
        dvd_track = args.includes?("--dvd-track")
        use_pss = args.includes?("--pss") || out_path.downcase.ends_with?(".pss") || out_path.downcase.ends_with?(".mpg")
        use_cvf = !use_pss || args.includes?("--cvf") || args.includes?("--cvf1")

        if use_cvf
          if args.includes?("--cvf1")
            fps_v1 = (fps_opt || "15").to_i? || 15
            w_v1 = 320
            h_v1 = 224
            if res_str
              parts = res_str.split("x")
              if parts.size == 2
                w_v1 = parts[0].to_i
                h_v1 = parts[1].to_i
              end
            end
            puts "[Citrine Video] Transcoding #{input} -> #{out_path} (Legacy CVF1 #{w_v1}x#{h_v1} @ #{fps_v1} FPS)..."
            if Importers::FluoriteMedia.convert_to_cvf(input, out_path, fps: fps_v1, width: w_v1, height: h_v1, loop_video: args.includes?("--loop"), cvf_version: 1)
              puts "[SUCCESS] CVF1 video stream exported (#{File.size(out_path) // 1024} KB, #{File.size(out_path) // 2048} sectors)."
            else
              puts "[ERROR] CVF1 video transcoding failed."
            end
            return
          end

          pr = Tools::VideoImporter.probe(input)
          max_mb = (extract_opt(args, "--max-mb") || "3950").to_u64? || 3950_u64
          budget_bytes = max_mb * 1024_u64 * 1024_u64

          req_w : Int32? = nil
          req_h : Int32? = nil
          if res_str && res_str.downcase != "auto"
            parts = res_str.downcase.split("x")
            if parts.size == 2
              req_w = parts[0].to_i?
              req_h = parts[1].to_i?
            end
          end

          req_fnum : Int32? = nil
          req_fden : Int32? = nil
          if fps_opt && fps_opt.downcase != "auto"
            if fps_opt.includes?("/")
              fp = fps_opt.split("/")
              req_fnum = fp[0].to_i?
              req_fden = fp[1].to_i?
            elsif fv = fps_opt.to_i?
              req_fnum = fv
              req_fden = 1
            end
          end

          aud_rate = (extract_opt(args, "--audio-rate") || "24000").to_i? || 24000
          stereo = !args.includes?("--mono")
          q_str = (extract_opt(args, "--quality") || "auto").downcase
          q_sym = case q_str
                  when "ultra"    then :ultra
                  when "high"     then :high
                  when "balanced" then :balanced
                  when "dvd_film" then :dvd_film
                  else                 :auto
                  end

          rec_w, rec_h, rec_fn, rec_fd = Tools::VideoImporter.recommend_ps2_geometry(pr, target_max_bytes: budget_bytes)
          disp_w = req_w || rec_w
          disp_h = req_h || rec_h
          disp_fn = req_fnum || rec_fn
          disp_fd = req_fden || rec_fd

          puts "======================================================================"
          puts "        CITRINE VIDEO IMPORT (CVF2 PSMCT16 + SPU2 STEREO RING)        "
          puts "======================================================================"
          puts "  Input:       #{input} (#{pr.width}x#{pr.height} #{pr.video_codec.upcase}, #{sprintf("%.2f", pr.duration_seconds)}s)"
          puts "  Output:      #{out_path}"
          puts "  Geometry:    #{disp_w}x#{disp_h} (DAR #{pr.aspect_num}:#{pr.aspect_den}) @ #{disp_fn}/#{disp_fd} FPS"
          puts "  Audio:       #{pr.has_audio ? "#{aud_rate} Hz #{stereo ? "True Stereo" : "Mono"} SPU2 ADPCM" : "None"}"
          puts "  Subtitles:   #{pr.subtitles.empty? ? "None" : pr.subtitles.map(&.display_label).join(", ")}"
          puts "----------------------------------------------------------------------"

          hdr = Tools::VideoImporter.import_cvf(
            input,
            out_path,
            probe_info: pr,
            width: req_w,
            height: req_h,
            fps_num: req_fnum,
            fps_den: req_fden,
            audio_rate: aud_rate,
            stereo: stereo,
            loop_video: args.includes?("--loop"),
            target_max_bytes: budget_bytes,
            quality: q_sym
          )

          if hdr
            mb = hdr.byte_size.to_f64 / (1024.0 * 1024.0)
            kbps = (hdr.byte_size.to_f64 * 8.0 / 1000.0) / ::Math.max(0.1, pr.duration_seconds)
            puts sprintf("[SUCCESS] CVF2 exported: %.2f MB (%d sectors, %d frames, %d keyframes, %.0f kbps)", mb, hdr.total_sectors, hdr.frame_count, hdr.index_entry_count, kbps)

            if args.includes?("--subtitles") && !pr.subtitles.empty?
              stem_out = out_path.ends_with?(".cvf") ? out_path[0, out_path.size - 4] : out_path
              pr.subtitles.each_with_index do |sub_s, si|
                cues = Tools::VideoImporter.extract_subtitles(input, sub_s)
                next if cues.empty?
                csub_path = "#{stem_out}.sub#{si}.csub"
                File.write(csub_path, Tools::VideoImporter.encode_csub(cues, language: sub_s.language, title: sub_s.display_label))
                puts "  + Subtitle Track ##{si + 1} (#{sub_s.display_label}): #{cues.size} cues -> #{csub_path}"
              end
            end

            if args.includes?("--verify")
              rep = Importers::CvfEncoder.verify_cvf2(out_path, input, sample_keyframes: 8)
              puts sprintf("  + Verification: Mean PSNR=%.2f dB (Min=%.2f dB), A/V Drift=%.1f ms, Index=%s, Chain=%s",
                rep.mean_psnr_db, rep.min_psnr_db, rep.av_drift_ms,
                rep.index_monotonic ? "OK" : "FAIL",
                rep.packet_chain_valid ? "OK" : "FAIL")
            end
          else
            puts "[ERROR] CVF2 video transcoding failed."
          end
          return
        end

        fps = (fps_opt || "15").to_i? || 15
        width = 512
        height = 448
        if res_str
          parts = res_str.split("x")
          if parts.size == 2
            width = parts[0].to_i
            height = parts[1].to_i
          end
        end

        puts "======================================================================"
        puts "              CITRINE VIDEO IMPORT (PS2 IPU MPEG-2)                  "
        puts "======================================================================"
        puts "  Input:       #{input}"
        puts "  Output:      #{out_path}"
        puts "  Framerate:   #{fps} FPS (downsampled for 4x DVD streaming limits)"
        puts "  Resolution:  #{width}x#{height}"
        puts "  Bitrate:     #{bitrate}"
        puts "  DVD Track:   #{dvd_track ? "YES (interleaved sector stream)" : "NO"}"
        puts "----------------------------------------------------------------------"

        config = Importers::FluoriteMedia::VideoConfig.new(
          fps: fps,
          width: width,
          height: height,
          bitrate: bitrate,
          dvd_track: dvd_track
        )

        status, metadata = Importers::FluoriteMedia.convert_video(input, out_path, config)
        if status.success?
          orig_kb = File.size(input) // 1024
          out_kb = File.size(out_path) // 1024
          puts "\n[SUCCESS] Video encoded successfully!"
          puts sprintf("  Size: %d KB -> %d KB (%.1f%% of original)", orig_kb, out_kb, (out_kb.to_f / orig_kb.to_f) * 100.0)
          if metadata
            puts "  DVD Track Sectors: #{metadata.total_sectors} sectors (2048 bytes/sec)"
            puts "  Descriptor:        #{out_path}.track_info"
          end
        else
          puts "\n[ERROR] FFmpeg video transcoding failed."
        end
      end

      private def self.run_cdda(args : Array(String))
        input = args.reject(&.starts_with?("-")).first?
        unless input && File.exists?(input)
          puts "Error: Input audio file not found."
          return
        end

        out_path = extract_opt(args, "-o") || "#{File.basename(input, File.extname(input))}.raw"
        rate = (extract_opt(args, "--rate") || "44100").to_i
        duration = extract_opt(args, "--duration").try(&.to_f64)

        puts "======================================================================"
        puts "              CITRINE RED BOOK CD-DA AUDIO IMPORT                    "
        puts "======================================================================"
        puts "  Input:       #{input}"
        puts "  Output:      #{out_path}"
        puts "  Sample Rate: #{rate} Hz"
        puts "  Channels:    2 (Stereo Linear PCM 16-bit LE)"
        puts "  Sector Size: 2,352 bytes (Red Book CD-DA)"
        if duration
          puts "  Duration:    #{duration} seconds"
        end
        puts "----------------------------------------------------------------------"

        config = Importers::FluoriteMedia::CddaConfig.new(
          sample_rate: rate,
          channels: 2,
          sector_size: 2352,
          duration_seconds: duration
        )

        if Importers::FluoriteMedia.convert_cdda(input, out_path, config)
          orig_kb = File.size(input) // 1024
          out_kb = File.size(out_path) // 1024
          sectors = File.size(out_path) // 2352
          puts "\n[SUCCESS] Audio encoded to Red Book CD-DA (.raw) successfully!"
          puts sprintf("  Size: %d KB -> %d KB (%d CD audio sectors)", orig_kb, out_kb, sectors)
        else
          puts "\n[ERROR] CD-DA audio transcoding failed."
        end
      end

      private def self.run_audio(args : Array(String))
        if args.includes?("--cdda")
          run_cdda(args)
          return
        end

        input = args.reject(&.starts_with?("-")).first?
        unless input && File.exists?(input)
          puts "Error: Input audio file not found."
          return
        end

        out_path = extract_opt(args, "-o") || "#{File.basename(input, File.extname(input))}.vag"
        rate = (extract_opt(args, "--rate") || "22050").to_i
        loop_audio = args.includes?("--loop")

        puts "======================================================================"
        puts "              CITRINE AUDIO IMPORT (SPU2 4-BIT ADPCM)                 "
        puts "======================================================================"
        puts "  Input:       #{input}"
        puts "  Output:      #{out_path}"
        puts "  Sample Rate: #{rate} Hz"
        puts "  Format:      Sony SPU2 4-bit ADPCM (4:1 hardware compression)"
        puts "  Loop Repeat: #{loop_audio}"
        puts "----------------------------------------------------------------------"

        config = Importers::FluoriteMedia::AudioConfig.new(
          sample_rate: rate,
          loop_audio: loop_audio
        )

        if Importers::FluoriteMedia.convert_audio(input, out_path, config)
          orig_kb = File.size(input) // 1024
          out_kb = File.size(out_path) // 1024
          puts "\n[SUCCESS] Audio encoded to SPU2 ADPCM (.vag) successfully!"
          puts sprintf("  Size: %d KB -> %d KB (75%% SPU2 RAM savings achieved)", orig_kb, out_kb)
        else
          puts "\n[ERROR] Audio transcoding failed."
        end
      end

      private def self.run_texture(args : Array(String))
        input = args.reject(&.starts_with?("-")).first?
        unless input && File.exists?(input)
          puts "Error: Input image file not found."
          return
        end

        out_path = extract_opt(args, "-o") || "#{File.basename(input, File.extname(input))}.cbt"
        clut = (extract_opt(args, "--clut") || "8").to_i

        width : Int32? = nil
        height : Int32? = nil
        if size_str = extract_opt(args, "--size")
          parts = size_str.split("x")
          if parts.size == 2
            width = parts[0].to_i
            height = parts[1].to_i
          end
        end

        puts "======================================================================"
        puts "              CITRINE TEXTURE IMPORT (GS CLUT PALETTED)               "
        puts "======================================================================"
        puts "  Input:       #{input}"
        puts "  Output:      #{out_path}"
        puts "  Palette:     CLUT#{clut} (#{clut == 8 ? 256 : 16} colors)"
        puts "  Target Size: #{width && height ? "#{width}x#{height}" : "original"}"
        puts "----------------------------------------------------------------------"

        config = Importers::FluoriteMedia::TextureConfig.new(
          clut_bits: clut,
          width: width,
          height: height
        )

        if Importers::FluoriteMedia.convert_texture(input, out_path, config)
          out_kb = File.size(out_path) // 1024
          puts "\n[SUCCESS] Texture exported to Citrine CBT format!"
          puts "  Output size: #{out_kb} KB"
        else
          puts "\n[ERROR] Texture conversion failed."
        end
      end

      private def self.run_auto(args : Array(String))
        input_dir = args.reject(&.starts_with?("-")).first?
        unless input_dir && Dir.exists?(input_dir)
          puts "Error: Input directory not found."
          return
        end

        out_dir = extract_opt(args, "-o") || "assets"

        puts "======================================================================"
        puts "              CITRINE AUTOMATIC BATCH MEDIA IMPORTER                  "
        puts "======================================================================"
        puts "  Scanning: #{input_dir}"
        puts "  Target:   #{out_dir}"
        puts "----------------------------------------------------------------------"

        count, orig_bytes, opt_bytes = Importers::FluoriteMedia.auto_import_directory(input_dir, out_dir) do |msg|
          puts "  * #{msg}"
        end

        puts "----------------------------------------------------------------------"
        puts sprintf("[COMPLETE] Converted %d media files.", count)
        if count > 0 && orig_bytes > 0
          orig_mb = orig_bytes.to_f / 1024.0 / 1024.0
          opt_mb = opt_bytes.to_f / 1024.0 / 1024.0
          savings = (1.0 - (opt_bytes.to_f / orig_bytes.to_f)) * 100.0
          puts sprintf("  Total storage: %.2f MB -> %.2f MB (%.1f%% memory saved!)", orig_mb, opt_mb, savings)
        end
      end

      private def self.run_stream(args : Array(String))
        input = args.reject(&.starts_with?("-")).first?
        unless input && File.exists?(input)
          puts "Error: Input audio file not found."
          return
        end

        out_path = extract_opt(args, "-o") || "#{File.basename(input, File.extname(input))}.cas"
        rate = (extract_opt(args, "--rate") || "24000").to_i
        stereo = !args.includes?("--mono")
        channels = stereo ? 2 : 1
        loop_audio = args.includes?("--loop")

        puts "======================================================================"
        puts "            CITRINE SPU2 OPTICAL STREAM IMPORT (.CAS)                 "
        puts "======================================================================"
        puts "  Input:       #{input}"
        puts "  Output:      #{out_path}"
        puts "  Sample Rate: #{rate} Hz (#{channels == 2 ? "Stereo" : "Mono"})"
        puts "  Loop Repeat: #{loop_audio}"
        puts "----------------------------------------------------------------------"

        if Importers::CasEncoder.encode_from_ffmpeg(input, out_path, sample_rate: rate, channels: channels, loop_audio: loop_audio)
          out_kb = File.size(out_path) // 1024
          puts "\n[SUCCESS] Optical audio stream exported to #{out_path} (#{out_kb} KB)!"
        else
          puts "\n[ERROR] CAS audio stream encoding failed."
        end
      end

      private def self.run_font(args : Array(String))
        input = args.reject(&.starts_with?("-")).first?
        unless input && File.exists?(input)
          puts "Error: Input font file not found."
          return
        end

        out_path = extract_opt(args, "-o") || "#{File.basename(input, File.extname(input))}.cbf"
        pt_size = (extract_opt(args, "--size") || "0").to_i
        pixel_snap = args.includes?("--pixel") || args.includes?("--nearest")
        unicode = args.includes?("--unicode") || args.includes?("--cjk")
        corpus_file = extract_opt(args, "--corpus")
        corpus_text = (corpus_file && File.exists?(corpus_file)) ? File.read(corpus_file) : ""

        fnt = if Importers::FontImporter.bitmap_format?(input)
                Tools::FontImporter.import(input, out_path, point_size: pt_size > 0 ? pt_size : 16)
              elsif unicode || !corpus_text.empty?
                presets = Tools::FontImporter::DEFAULT_UNICODE_PRESETS.dup
                presets << :jis_common if args.includes?("--cjk")
                Tools::FontImporter.import_unicode(
                  input,
                  out_path,
                  point_size: pt_size,
                  presets: presets,
                  corpus: corpus_text,
                  pixel_snap: pixel_snap
                )
              else
                Tools::FontImporter.import(
                  input,
                  out_path,
                  point_size: pt_size,
                  pixel_snap: pixel_snap
                )
              end

        puts "[SUCCESS] Font exported to #{out_path} (size=#{fnt.size}px, lh=#{fnt.line_height}px, #{fnt.glyphs.size} glyphs, #{fnt.page_count} page(s), #{File.size(out_path) // 1024} KB)."
      end

      private def self.run_model(args : Array(String))
        input = args.reject(&.starts_with?("-")).first?
        unless input && File.exists?(input)
          puts "Error: Input model file not found."
          return
        end

        out_path = extract_opt(args, "-o") || "#{File.basename(input, File.extname(input))}.cbm"
        tex_size = (extract_opt(args, "--tex-size") || "256").to_i.clamp(16, 512)
        subdiv = (extract_opt(args, "--subdivide") || "0").to_f32
        simplify = (extract_opt(args, "--simplify") || "0").to_i
        nearest = args.includes?("--nearest")

        mdl, cbts = Tools::ModelImporter.import_cbm(
          input,
          out_path,
          texture_out_dir: File.dirname(File.expand_path(out_path)),
          max_tex_dim: tex_size,
          subdivide_edge: subdiv,
          simplify_grid: simplify,
          force_nearest: nearest
        )
        total_v = mdl.meshes.sum(&.vertex_count)
        total_t = mdl.meshes.sum(&.triangle_count)
        puts "[SUCCESS] 3D Model exported to #{out_path} (#{mdl.meshes.size} mesh(es), #{mdl.materials.size} material(s), #{total_v} verts, #{total_t} tris, #{cbts.size} .cbt texture(s), #{File.size(out_path) // 1024} KB)."
      end

      private def self.run_probe(args : Array(String))
        input = args.reject(&.starts_with?("-")).first?
        unless input && File.exists?(input)
          puts "Error: File not found."
          return
        end

        ext = File.extname(input).downcase
        if Tools::ModelImporter.supported_extension?(ext) || ext == ".cbm"
          mdl = Tools::ModelImporter.load_source_model(input)
          tot_v = mdl.meshes.sum(&.vertex_count)
          tot_t = mdl.meshes.sum(&.triangle_count)
          b = mdl.bounds
          puts "======================================================================"
          puts "                      CITRINE 3D MODEL PROBE                          "
          puts "======================================================================"
          puts "  File:      #{input} (#{File.size(input) // 1024} KB)"
          puts "  Meshes:    #{mdl.meshes.size} (#{tot_v} vertices, #{tot_t} triangles)"
          puts "  Materials: #{mdl.materials.size}"
          puts sprintf("  Bounds:    (%.3f, %.3f, %.3f) .. (%.3f, %.3f, %.3f)", b.min_x, b.min_y, b.min_z, b.max_x, b.max_y, b.max_z)
          mdl.materials.each_with_index do |m, idx|
            c = m.diffuse_color
            tex_desc = m.embedded_image_bytes ? "<embedded #{m.embedded_image_mime} #{m.embedded_image_bytes.not_nil!.size // 1024}KB>" : (m.texture_path.empty? ? "<none>" : m.texture_path)
            puts "    Mat ##{idx} '#{m.name}': RGBA(#{c[0]},#{c[1]},#{c[2]},#{c[3]}) tex=#{tex_desc} filter=#{m.nearest_filter ? "NEAREST" : "LINEAR"} wrap=#{m.clamp_u ? "CLAMP" : "REPEAT"}/#{m.clamp_v ? "CLAMP" : "REPEAT"} blend=#{m.blend_mode} cutout=#{m.alpha_mask ? m.alpha_cutoff : 0} unlit=#{m.unlit}"
          end
          puts "======================================================================"
          return
        elsif ext == ".cbt" && File.size(input) >= 10
          bytes = File.read(input).to_slice
          w = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[4, 2])
          h = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[6, 2])
          fmt = bytes[8]
          has_pal = bytes[9] != 0
          puts "Citrine CBT1 Texture: #{input} -> #{w}x#{h}, PSM=0x#{fmt.to_s(16)}, paletted=#{has_pal}, #{bytes.size // 1024} KB"
          return
        elsif ext == ".cbf" && File.size(input) >= 16
          bytes = File.read(input).to_slice
          magic = String.new(bytes[0, 4])
          sz = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[6, 2])
          aw = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[8, 2])
          ah = IO::ByteFormat::LittleEndian.decode(UInt16, bytes[10, 2])
          gc = IO::ByteFormat::LittleEndian.decode(UInt32, bytes[12, 4])
          pg = magic == "CBF2" && bytes.size >= 18 ? IO::ByteFormat::LittleEndian.decode(UInt16, bytes[16, 2]) : 1_u16
          puts "Citrine #{magic} Font: #{input} -> size=#{sz}px, atlas=#{aw}x#{ah}x#{pg} page(s), glyphs=#{gc}, #{bytes.size // 1024} KB"
          return
        elsif [".ttf", ".ttc", ".otf", ".otc", ".woff"].includes?(ext)
          raw = File.read(input).to_slice
          if meta = Importers::FontFormatsExt.probe_sfnt_metadata(raw)
            npt = Importers::FontImporter.detect_native_pixel_size(raw)
            outline_kind = meta[:is_cff] ? "PostScript CFF" : "TrueType glyf"
            wrap_kind = meta[:is_woff] ? "WOFF 1.0 -> #{outline_kind}" : outline_kind
            puts "Citrine SFNT Font Probe: #{input} -> '#{meta[:family]}' (#{meta[:subfamily]}), #{wrap_kind}, upm=#{meta[:upm]}, glyphs=#{meta[:num_glyphs]}, cmap_chars=#{meta[:char_count]}, native_px=#{npt || "vector"}"
            return
          end
        end

        res = Importers::FluoriteMedia.probe(input)
        puts "======================================================================"
        puts "                      CITRINE MEDIA PROBE                             "
        puts "======================================================================"
        puts "  File:     #{input}"
        puts "  Format:   #{res.format_name} (#{res.format.format_long_name || "unknown"})"
        puts "  Duration: #{res.duration_formatted}"
        puts "  Size:     #{res.human_size}"
        puts sprintf("  Streams:  %d total", res.streams.size)
        res.streams.each_with_index do |s, idx|
          puts sprintf("    Stream #%d: %s (%s)", idx, s.codec_type, s.codec_name)
          if s.codec_type == "video"
            puts sprintf("      Resolution: %dx%d, FPS: %.2f", s.width || 0, s.height || 0, s.fps)
          elsif s.codec_type == "audio"
            puts sprintf("      Sample rate: %d Hz, Channels: %d", s.sample_rate || 0, s.channels || 0)
          end
        end
        puts "======================================================================"
      end

      private def self.run_single_file(path : String, args : Array(String))
        ext = File.extname(path).downcase
        case ext
        when ".mp4", ".mkv", ".avi", ".mov", ".webm"
          run_video([path] + args)
        when ".mp3", ".wav", ".ogg", ".flac", ".m4a", ".aac"
          run_audio([path] + args)
        when ".png", ".jpg", ".jpeg", ".bmp", ".tga", ".webp"
          run_texture([path] + args)
        when ".glb", ".gltf", ".obj", ".fbx", ".dae", ".stl"
          run_model([path] + args)
        when ".ttf", ".ttc", ".otf", ".otc", ".woff", ".fnt", ".bdf", ".hex"
          run_font([path] + args)
        else
          puts "Unsupported media format: #{ext}"
        end
      end

      private def self.extract_opt(args : Array(String), flag : String) : String?
        if idx = args.index(flag)
          args[idx + 1]?
        else
          nil
        end
      end
    end
  end
end
