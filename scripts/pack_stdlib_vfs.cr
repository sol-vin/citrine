# Packs sol-vin/crystal's runtime standard library (`src/`) PLUS Citrine's
# compile-time tools SDK (`citrine/tools`, `citrine/importers`, `citrine/iso`,
# `citrine/gs`, and `fluorite` probe/DSL models) into `stdlib_vfs.zip` and
# `stdlib_vfs_blob.c` so `{{ run("tools/*.cr") }}` macro scripts compile
# in-browser inside `citrine_tool_compiler.wasm.gz` with zero extra network requests.

require "compress/zip"
require "digest/sha256"
require "file_utils"

crystal_src = Path.new(ARGV[0]? || File.expand_path("../../crystal/src", __DIR__)).expand
citrine_root = Path.new(ARGV[1]? || File.expand_path("..", __DIR__)).expand
out_zip = Path.new(ARGV[2]? || File.expand_path("../c_src/build/web/stdlib_vfs.zip", __DIR__)).expand
c_blob_path = Path.new(ARGV[3]? || File.expand_path("../c_src/build/web/stdlib_vfs_blob.c", __DIR__)).expand

unless Dir.exists?(crystal_src)
  STDERR.puts "Error: Crystal src directory not found at #{crystal_src}"
  exit 1
end

FileUtils.mkdir_p(out_zip.parent)
FileUtils.mkdir_p(c_blob_path.parent)

std_files = Dir.glob(crystal_src.to_s.gsub('\\', '/') + "/**/*", follow_symlinks: true).select do |f|
  next false if File.directory?(f)
  rel = Path.new(f).relative_to(crystal_src).to_s.gsub('\\', '/')
  if rel.starts_with?("compiler/")
    allowed_syntax = rel == "compiler/crystal/syntax.cr" ||
                     rel.starts_with?("compiler/crystal/syntax/") ||
                     rel == "compiler/crystal/exception.cr" ||
                     rel == "compiler/crystal/warnings.cr" ||
                     rel == "compiler/crystal/util.cr" ||
                     rel == "compiler/crystal/error.cr"
    next false unless allowed_syntax
  end
  rel.ends_with?(".cr") || rel.ends_with?(".c") || rel.ends_with?(".h") || rel.ends_with?(".html") || rel.ends_with?(".ecr") || rel == "VERSION"
end.sort!

citrine_src = citrine_root.join("src")
shim_root = citrine_src.join("citrine", "web", "wasm_stdlib_shims")
shim_files = if Dir.exists?(shim_root)
               Dir.glob(shim_root.to_s.gsub('\\', '/') + "/**/*.cr").reject { |f| File.directory?(f) }.sort!
             else
               [] of String
             end

citrine_sdk_files = Dir.glob(citrine_src.to_s.gsub('\\', '/') + "/citrine/**/*").select do |f|
  next false if File.directory?(f) || !f.ends_with?(".cr")
  rel = Path.new(f).relative_to(citrine_src).to_s.gsub('\\', '/')
  next false if rel.starts_with?("citrine/web/") ||
                rel.starts_with?("citrine/docs/") ||
                rel.starts_with?("citrine/cli/") ||
                rel.starts_with?("citrine/debugger/") ||
                rel.starts_with?("citrine/runner/") ||
                rel.starts_with?("citrine/spec/") ||
                rel == "citrine/core/regression.cr" ||
                rel == "citrine/dsl/regression.cr"
  true
end.sort!

fluorite_src = citrine_root.join("lib", "fluorite", "src")
fluorite_files = if Dir.exists?(fluorite_src)
                   Dir.glob(fluorite_src.to_s.gsub('\\', '/') + "/**/*.cr").reject { |f| File.directory?(f) }.sort!
                 else
                   [] of String
                 end

libffmpeg_src = citrine_root.join("lib", "libffmpeg", "src")
libffmpeg_files = if Dir.exists?(libffmpeg_src)
                    Dir.glob(libffmpeg_src.to_s.gsub('\\', '/') + "/**/*.cr").reject { |f| File.directory?(f) }.sort!
                  else
                    [] of String
                  end

added = Set(String).new

File.open(out_zip, "wb") do |io|
  Compress::Zip::Writer.open(io) do |zip|
    # Add pure-Crystal `-Dwithout_openssl` digest shims FIRST so `require "digest/sha1"` works without libcrypto!
    shim_files.each do |f|
      rel = Path.new(f).relative_to(shim_root).to_s.gsub('\\', '/')
      zpath = "src/#{rel}"
      next if added.includes?(zpath)
      added << zpath
      File.open(f, "rb") { |in_io| zip.add(zpath, in_io) }
    end

    std_files.each do |f|
      rel = Path.new(f).relative_to(crystal_src).to_s.gsub('\\', '/')
      zpath = "src/#{rel}"
      next if added.includes?(zpath)
      added << zpath
      File.open(f, "rb") { |in_io| zip.add(zpath, in_io) }
    end

    citrine_sdk_files.each do |f|
      rel = Path.new(f).relative_to(citrine_src).to_s.gsub('\\', '/')
      zpath = "src/#{rel}"
      next if added.includes?(zpath)
      added << zpath
      File.open(f, "rb") { |in_io| zip.add(zpath, in_io) }
    end

    fluorite_files.each do |f|
      rel = Path.new(f).relative_to(fluorite_src).to_s.gsub('\\', '/')
      zpath = "src/#{rel}"
      next if added.includes?(zpath)
      added << zpath
      File.open(f, "rb") { |in_io| zip.add(zpath, in_io) }
    end

    libffmpeg_files.each do |f|
      rel = Path.new(f).relative_to(libffmpeg_src).to_s.gsub('\\', '/')
      zpath = "src/#{rel}"
      next if added.includes?(zpath)
      added << zpath
      File.open(f, "rb") { |in_io| zip.add(zpath, in_io) }
    end
  end
end

raw_bytes = File.open(out_zip, "rb") { |f| io = IO::Memory.new; IO.copy(f, io); io.to_slice }
sha = Digest::SHA256.hexdigest(raw_bytes)[0, 16]
File.write(out_zip.parent.join("stdlib_vfs.sha256"), sha)

File.open(c_blob_path, "wb") do |cf|
  cf << "#include <stddef.h>\n\n"
  cf << "static const unsigned char kWavelliteStdlibVfsZip[" << raw_bytes.size << "] = {\n  "
  raw_bytes.each_with_index do |b, idx|
    cf << "0x" << b.to_s(16).rjust(2, '0') << ","
    if (idx + 1) % 24 == 0
      cf << "\n  "
    end
  end
  cf << "\n};\n\n"
  cf << "#define WAVELLITE_VFS_API __attribute__((visibility(\"default\")))\n\n"
  cf << "WAVELLITE_VFS_API const unsigned char *wavellite_stdlib_vfs_data(size_t *out_len) {\n"
  cf << "  if (out_len) *out_len = sizeof(kWavelliteStdlibVfsZip);\n"
  cf << "  return kWavelliteStdlibVfsZip;\n"
  cf << "}\n\n"
  cf << "WAVELLITE_VFS_API const char *wavellite_stdlib_vfs_sha256(void) {\n"
  cf << "  return \"" << sha << "\";\n"
  cf << "}\n"
end

sz_kb = (File.size(out_zip) / 1024.0).round(1)
puts "[CitrineVFS] Packed #{added.size} stdlib + citrine/tools files into #{out_zip.basename} (#{sz_kb} KB, sha=#{sha})"
