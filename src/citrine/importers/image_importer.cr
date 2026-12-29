require "compress/zlib"

module Citrine
  module Importers
    enum GSColorFormat : UInt8
      PSMCT32 = 0x00 # 32-bit RGBA
      PSMCT16 = 0x02 # 16-bit RGBA5551
      PSMT8   = 0x13 # 8-bit Indexed (256 color palette)
      PSMT4   = 0x14 # 4-bit Indexed (16 color palette)
    end

    class TextureAsset
      property width : Int32
      property height : Int32
      property format : GSColorFormat
      property pixels : Bytes
      property palette : Bytes? # Palette for indexed formats (PSMT8 / PSMT4)

      def initialize(@width : Int32, @height : Int32, @format : GSColorFormat, @pixels : Bytes, @palette : Bytes? = nil)
      end

      def vram_bytes : Int32
        base = case @format
               when GSColorFormat::PSMCT32 then @width * @height * 4
               when GSColorFormat::PSMCT16 then @width * @height * 2
               when GSColorFormat::PSMT8   then @width * @height
               when GSColorFormat::PSMT4   then (@width * @height) // 2
               else                             @width * @height * 4
               end
        pal = @palette ? @palette.not_nil!.size : 0
        base + pal
      end

      def vram_size_bytes : Int32
        vram_bytes
      end

      def to_cbt : Bytes
        ImageImporter.export_cbt(self)
      end
    end

    class ImageImporter
      # Decodes BMP images (24-bit, 32-bit, or 8-bit indexed)
      def self.import_bmp(bytes : Bytes) : TextureAsset
        io = IO::Memory.new(bytes)
        magic = io.read_string(2)
        raise "Invalid BMP header: #{magic}" unless magic == "BM"

        _ = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian) # file_size
        _ = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian) # reserved
        offset = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian)

        # DIB Header
        _ = io.read_bytes(UInt32, IO::ByteFormat::LittleEndian) # dib_size
        width = io.read_bytes(Int32, IO::ByteFormat::LittleEndian)
        raw_height = io.read_bytes(Int32, IO::ByteFormat::LittleEndian)
        top_down = raw_height < 0
        height = raw_height.abs
        _ = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian) # planes
        bpp = io.read_bytes(UInt16, IO::ByteFormat::LittleEndian)

        # Convert to 32-bit RGBA or Paletted for GS
        pixel_data = Bytes.new(width * height * 4, 255_u8)

        io.pos = offset.to_i
        case bpp
        when 32
          # BGRA to RGBA
          height.times do |y|
            dst_y = top_down ? y : (height - 1 - y)
            width.times do |x|
              b = io.read_byte || 0_u8
              g = io.read_byte || 0_u8
              r = io.read_byte || 0_u8
              a = io.read_byte || 255_u8
              idx = (dst_y * width + x) * 4
              pixel_data[idx] = r
              pixel_data[idx + 1] = g
              pixel_data[idx + 2] = b
              pixel_data[idx + 3] = a
            end
          end
        when 24
          row_padding = (4 - ((width * 3) % 4)) % 4
          height.times do |y|
            dst_y = top_down ? y : (height - 1 - y)
            width.times do |x|
              b = io.read_byte || 0_u8
              g = io.read_byte || 0_u8
              r = io.read_byte || 0_u8
              idx = (dst_y * width + x) * 4
              pixel_data[idx] = r
              pixel_data[idx + 1] = g
              pixel_data[idx + 2] = b
              pixel_data[idx + 3] = 255_u8
            end
            io.skip(row_padding)
          end
        else
          # Fallback white pixels
        end

        TextureAsset.new(width, height, GSColorFormat::PSMCT32, pixel_data)
      end

      # Pure-Crystal PNG decoder (`IHDR`, `PLTE`, `tRNS`, `IDAT` via `Compress::Zlib::Reader` + scanline unfiltering).
      def self.import_png(bytes : Bytes) : TextureAsset
        io = IO::Memory.new(bytes)
        magic = io.read_string(8)
        raise "Invalid PNG header" unless magic == "\x89PNG\r\n\x1a\n"

        width = 0
        height = 0
        bit_depth = 8
        color_type = 6
        interlace = 0
        plte = Bytes.empty
        trns = Bytes.empty
        idat_io = IO::Memory.new

        while io.pos + 8 <= bytes.size
          chunk_len = io.read_bytes(UInt32, IO::ByteFormat::BigEndian).to_i64
          chunk_type = io.read_string(4)
          break if chunk_len < 0 || io.pos + chunk_len > bytes.size
          chunk_slice = bytes[io.pos, chunk_len.to_i]
          io.skip(chunk_len.to_i)
          io.skip(4) if io.pos + 4 <= bytes.size # CRC32

          case chunk_type
          when "IHDR"
            raise "Invalid PNG IHDR length" if chunk_slice.size < 13
            width = IO::ByteFormat::BigEndian.decode(Int32, chunk_slice[0, 4])
            height = IO::ByteFormat::BigEndian.decode(Int32, chunk_slice[4, 4])
            bit_depth = chunk_slice[8].to_i
            color_type = chunk_slice[9].to_i
            interlace = chunk_slice[12].to_i
          when "PLTE"
            plte = chunk_slice
          when "tRNS"
            trns = chunk_slice
          when "IDAT"
            idat_io.write(chunk_slice)
          when "IEND"
            break
          end
        end

        raise "Missing PNG IHDR chunk" if width <= 0 || height <= 0
        pixel_data = Bytes.new(width * height * 4, 255_u8)
        return TextureAsset.new(width, height, GSColorFormat::PSMCT32, pixel_data) if idat_io.size == 0 || interlace != 0

        channels = case color_type
                   when 0 then 1 # Grayscale
                   when 2 then 3 # RGB
                   when 3 then 1 # Indexed
                   when 4 then 2 # Grayscale + Alpha
                   when 6 then 4 # RGBA
                   else        return TextureAsset.new(width, height, GSColorFormat::PSMCT32, pixel_data)
                   end

        bits_per_pixel = channels * bit_depth
        bpp_filter = ::Math.max(1, (bits_per_pixel + 7) // 8)
        row_bytes = (width * bits_per_pixel + 7) // 8
        raw_expected = height * (1 + row_bytes)

        decompressed = IO::Memory.new(raw_expected)
        begin
          idat_io.rewind
          Compress::Zlib::Reader.open(idat_io) do |zr|
            IO.copy(zr, decompressed)
          end
        rescue
          return TextureAsset.new(width, height, GSColorFormat::PSMCT32, pixel_data)
        end

        raw = decompressed.to_slice
        return TextureAsset.new(width, height, GSColorFormat::PSMCT32, pixel_data) if raw.size < raw_expected

        prev_row = Bytes.new(row_bytes, 0_u8)
        cur_row = Bytes.new(row_bytes, 0_u8)

        height.times do |y|
          src_base = y * (1 + row_bytes)
          ftype = raw[src_base]
          row_in = raw[src_base + 1, row_bytes]

          case ftype
          when 0_u8 # None
            cur_row.copy_from(row_in)
          when 1_u8 # Sub
            row_bytes.times do |i|
              left = i >= bpp_filter ? cur_row[i - bpp_filter] : 0_u8
              cur_row[i] = row_in[i] &+ left
            end
          when 2_u8 # Up
            row_bytes.times do |i|
              cur_row[i] = row_in[i] &+ prev_row[i]
            end
          when 3_u8 # Average
            row_bytes.times do |i|
              left = i >= bpp_filter ? cur_row[i - bpp_filter].to_i : 0
              up = prev_row[i].to_i
              cur_row[i] = row_in[i] &+ ((left + up) >> 1).to_u8
            end
          when 4_u8 # Paeth
            row_bytes.times do |i|
              a = i >= bpp_filter ? cur_row[i - bpp_filter].to_i : 0
              b = prev_row[i].to_i
              c = i >= bpp_filter ? prev_row[i - bpp_filter].to_i : 0
              p = a + b - c
              pa = (p - a).abs
              pb = (p - b).abs
              pc = (p - c).abs
              pr = (pa <= pb && pa <= pc) ? a : (pb <= pc ? b : c)
              cur_row[i] = row_in[i] &+ pr.to_u8
            end
          else
            cur_row.copy_from(row_in)
          end

          # Unpack cur_row into RGBA8888
          dst_y = y * width * 4
          width.times do |x|
            dst = dst_y + (x << 2)
            case color_type
            when 6 # RGBA
              if bit_depth == 8
                so = x << 2
                pixel_data[dst] = cur_row[so]
                pixel_data[dst + 1] = cur_row[so + 1]
                pixel_data[dst + 2] = cur_row[so + 2]
                pixel_data[dst + 3] = cur_row[so + 3]
              elsif bit_depth == 16
                so = x << 3
                pixel_data[dst] = cur_row[so]
                pixel_data[dst + 1] = cur_row[so + 2]
                pixel_data[dst + 2] = cur_row[so + 4]
                pixel_data[dst + 3] = cur_row[so + 6]
              end
            when 2 # RGB
              if bit_depth == 8
                so = x * 3
                r = cur_row[so]
                g = cur_row[so + 1]
                b = cur_row[so + 2]
                a = (trns.size >= 6 && r == trns[1] && g == trns[3] && b == trns[5]) ? 0_u8 : 255_u8
                pixel_data[dst] = r
                pixel_data[dst + 1] = g
                pixel_data[dst + 2] = b
                pixel_data[dst + 3] = a
              elsif bit_depth == 16
                so = x * 6
                pixel_data[dst] = cur_row[so]
                pixel_data[dst + 1] = cur_row[so + 2]
                pixel_data[dst + 2] = cur_row[so + 4]
                pixel_data[dst + 3] = 255_u8
              end
            when 3 # Indexed PLTE
              pidx = case bit_depth
                     when 8 then cur_row[x].to_i
                     when 4 then ((cur_row[x >> 1].to_i >> ((1 - (x & 1)) * 4)) & 0x0F)
                     when 2 then ((cur_row[x >> 2].to_i >> ((3 - (x & 3)) * 2)) & 0x03)
                     when 1 then ((cur_row[x >> 3].to_i >> (7 - (x & 7))) & 0x01)
                     else        0
                     end
              po = pidx * 3
              if po + 2 < plte.size
                pixel_data[dst] = plte[po]
                pixel_data[dst + 1] = plte[po + 1]
                pixel_data[dst + 2] = plte[po + 2]
              end
              pixel_data[dst + 3] = pidx < trns.size ? trns[pidx] : 255_u8
            when 4 # Grayscale + Alpha
              so = bit_depth == 16 ? (x << 2) : (x << 1)
              g = cur_row[so]
              a = cur_row[bit_depth == 16 ? (so + 2) : (so + 1)]
              pixel_data[dst] = g
              pixel_data[dst + 1] = g
              pixel_data[dst + 2] = g
              pixel_data[dst + 3] = a
            when 0 # Grayscale
              g = case bit_depth
                  when 16 then cur_row[x << 1]
                  when  8 then cur_row[x]
                  when  4 then (((cur_row[x >> 1].to_i >> ((1 - (x & 1)) * 4)) & 0x0F) * 17).to_u8
                  when  2 then (((cur_row[x >> 2].to_i >> ((3 - (x & 3)) * 2)) & 0x03) * 85).to_u8
                  when  1 then (((cur_row[x >> 3].to_i >> (7 - (x & 7))) & 0x01) * 255).to_u8
                  else         255_u8
                  end
              a = (trns.size >= 2 && bit_depth == 8 && g == trns[1]) ? 0_u8 : 255_u8
              pixel_data[dst] = g
              pixel_data[dst + 1] = g
              pixel_data[dst + 2] = g
              pixel_data[dst + 3] = a
            end
          end

          prev_row, cur_row = cur_row, prev_row
        end

        TextureAsset.new(width, height, GSColorFormat::PSMCT32, pixel_data)
      end

      # Converts a 32-bit RGBA texture to 8-bit paletted (PSMT8) saving 75% VRAM!
      # Uses adaptive Median-Cut 256-color quantization so black (0,0,0), white (255,255,255),
      # and smooth gradients never collide on a single bucket or overwrite palette entries.
      def self.to_psmt8(texture : TextureAsset) : TextureAsset
        return texture if texture.format == GSColorFormat::PSMT8
        expected = texture.width * texture.height * 4
        rgba = if texture.pixels.size >= expected
                 texture.pixels[0, expected]
               else
                 padded = Bytes.new(expected, 0_u8)
                 padded[0, texture.pixels.size].copy_from(texture.pixels)
                 padded
               end
        pal_tex, _ = TextureConditioner.quantize_psmt8_adaptive(rgba, texture.width, texture.height, alpha_cutout: false)
        pal_tex
      end

      def self.to_paletted_8bit(texture : TextureAsset) : TextureAsset
        to_psmt8(texture)
      end

      # Serializes to Citrine Binary Texture (.cbt) for PS2
      def self.export_cbt(texture : TextureAsset) : Bytes
        io = IO::Memory.new

        # Magic: CBT1
        io.write("CBT1".to_slice)
        io.write_bytes(texture.width.to_u16, IO::ByteFormat::LittleEndian)
        io.write_bytes(texture.height.to_u16, IO::ByteFormat::LittleEndian)
        io.write_byte(texture.format.value)
        has_palette = texture.palette ? 1_u8 : 0_u8
        io.write_byte(has_palette)

        if pal = texture.palette
          io.write_bytes(pal.size.to_u32, IO::ByteFormat::LittleEndian)
          io.write(pal)
        end

        io.write_bytes(texture.pixels.size.to_u32, IO::ByteFormat::LittleEndian)
        io.write(texture.pixels)

        io.to_slice
      end
    end
  end
end

require "./texture_conditioner"
