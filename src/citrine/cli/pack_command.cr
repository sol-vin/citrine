require "../iso/pak_builder"

module Citrine
  module CLI
    class PackCommand
      alias PakBuilder = Citrine::ISO::PakBuilder

      def self.run(args : Array(String))
        if args.empty? || args.includes?("-h") || args.includes?("--help")
          print_help
          return
        end

        sub = args[0]
        if sub == "list" || sub == "inspect"
          inspect_pak(args[1..])
          return
        end

        input_dir = args.reject(&.starts_with?("-")).first?
        unless input_dir && Dir.exists?(input_dir)
          STDERR.puts "Error: Input directory '#{input_dir}' not found."
          print_help
          exit(1)
        end

        out_idx = args.index("-o") || args.index("--out")
        out_pak = out_idx ? args[out_idx + 1]? : nil
        out_pak ||= "#{File.basename(File.expand_path(input_dir)).upcase}.PAK"

        zone_idx = args.index("--zone")
        zone_id = zone_idx ? (args[zone_idx + 1]?.try(&.to_u16?) || 0_u16) : 0_u16

        raw_items = [] of Tuple(String, Bytes, UInt16)
        base_abs = File.expand_path(input_dir).gsub('\\', '/').rstrip('/')

        Dir.glob("#{base_abs}/**/*").sort!.each do |f|
          next unless File.file?(f)
          rel = f.gsub('\\', '/')[(base_abs.size + 1)..-1]
          raw_items << {rel, File.read(f).to_slice, 0_u16}
        end

        archive = PakBuilder.build(raw_items, name: File.basename(out_pak).upcase, zone_id: zone_id)
        File.write(out_pak, archive.bytes)
        puts "[Citrine Pack] Built #{out_pak} (#{archive.entries.size} files, #{archive.total_sectors} sectors, #{archive.bytes.size} bytes)."
      end

      private def self.inspect_pak(args : Array(String))
        pak_path = args.first?
        unless pak_path && File.exists?(pak_path)
          STDERR.puts "Usage: citrine pack list <archive.pak>"
          exit(1)
        end

        bytes = File.read(pak_path).to_slice
        entries = PakBuilder.read(bytes)
        puts "Archive: #{pak_path} (#{bytes.size} bytes, #{bytes.size // 2048} sectors, #{entries.size} entries)"
        entries.each_with_index do |e, i|
          rep = (e.flags & PakBuilder::FLAG_REPLICA) != 0 ? " [REPLICA]" : ""
          puts sprintf("  [%03d] sec=%06d size=%8dB hash=0x%08x  %s%s", i, e.offset_sector, e.byte_size, e.path_hash, e.logical_path, rep)
        end
      end

      def self.print_help
        puts <<-HELP
        Usage:
          citrine pack <input_dir> [-o <output.pak>] [--zone <id>]
          citrine pack list <archive.pak>

        Packages assets into a 2,048-byte sector-aligned PlayStation 2 CPA1 (.PAK) archive.
        HELP
      end
    end
  end
end
