require "./spec_helper"
require "compress/zlib"
require "digest/crc32"

describe Citrine::Importers::FontImporter do
  it "imports AngelCode .fnt file and metrics" do
    fnt_text = <<-FNT
    info face="Arial" size=16 bold=0 italic=0
    common lineHeight=20 base=15 scaleW=256 scaleH=256 pages=1
    page id=0 file="arial_0.png"
    chars count=3
    char id=65 x=0 y=0 width=12 height=16 xoffset=0 yoffset=2 xadvance=13 page=0
    char id=66 x=14 y=0 width=11 height=16 xoffset=1 yoffset=2 xadvance=13 page=0
    char id=67 x=27 y=0 width=12 height=16 xoffset=0 yoffset=2 xadvance=13 page=0
    FNT

    font = Citrine::Importers::FontImporter.import_fnt(fnt_text, "arial")
    font.name.should eq("arial")
    font.line_height.should eq(20)
    font.base.should eq(15)
    font.glyphs.size.should eq(3)
    font['A'].xadvance.should eq(13)
    font['B'].width.should eq(11)

    cbf_bytes = font.to_cbf
    String.new(cbf_bytes[0..3]).should eq("CBF1")
  end

  it "parses TrueType SFNT directory structure and produces 256x256 GS atlas" do
    # Build minimal valid TrueType SFNT header: 12-byte header + 1 table record (16 bytes)
    ttf_io = IO::Memory.new
    # scalarType: 0x00010000 (OpenType / TrueType 1.0)
    ttf_io.write(Bytes[0x00, 0x01, 0x00, 0x00])
    ttf_io.write_bytes(1_u16, IO::ByteFormat::BigEndian)  # numTables = 1
    ttf_io.write_bytes(16_u16, IO::ByteFormat::BigEndian) # searchRange
    ttf_io.write_bytes(1_u16, IO::ByteFormat::BigEndian)  # entrySelector
    ttf_io.write_bytes(0_u16, IO::ByteFormat::BigEndian)  # rangeShift

    # Table record: tag="head", checkSum=0, offset=28, length=54
    ttf_io.write("head".to_slice)
    ttf_io.write_bytes(0_u32, IO::ByteFormat::BigEndian)
    ttf_io.write_bytes(28_u32, IO::ByteFormat::BigEndian)
    ttf_io.write_bytes(54_u32, IO::ByteFormat::BigEndian)

    # 54 bytes of dummy head table
    54.times { ttf_io.write_byte(0_u8) }

    font = Citrine::Importers::FontImporter.import_ttf(ttf_io.to_slice, point_size: 16, name: "truetype_test")
    font.texture_w.should eq(256)
    font.texture_h.should eq(256)
    font.glyphs.size.should be > 0
    font.has_key?('A').should be_true
    font.has_key?('Z').should be_true

    cbf = font.to_cbf
    String.new(cbf[0..3]).should eq("CBF1")
  end

  it "rasterizes real TrueType glyf contours with non-zero winding holes and distinct glyph bitmaps" do
    # Build a complete valid TrueType SFNT containing cmap(fmt 4), head, hhea, maxp, hmtx, loca, and glyf:
    # Glyph 0 (.notdef), Glyph 1 ('I': narrow vertical stem), Glyph 2 ('O': outer square + counter-clockwise inner hole!)
    head = IO::Memory.new
    head.write_bytes(0x00010000_u32, IO::ByteFormat::BigEndian)
    head.write_bytes(0x00010000_u32, IO::ByteFormat::BigEndian)
    head.write_bytes(0_u32, IO::ByteFormat::BigEndian)
    head.write_bytes(0x5F0F3CF5_u32, IO::ByteFormat::BigEndian)
    head.write_bytes(0_u16, IO::ByteFormat::BigEndian)
    head.write_bytes(1000_u16, IO::ByteFormat::BigEndian) # unitsPerEm = 1000
    16.times { head.write_byte(0_u8) }
    head.write_bytes(0_i16, IO::ByteFormat::BigEndian)
    head.write_bytes(-200_i16, IO::ByteFormat::BigEndian)
    head.write_bytes(800_i16, IO::ByteFormat::BigEndian)
    head.write_bytes(800_i16, IO::ByteFormat::BigEndian)
    head.write_bytes(0_u16, IO::ByteFormat::BigEndian)
    head.write_bytes(8_u16, IO::ByteFormat::BigEndian)
    head.write_bytes(2_i16, IO::ByteFormat::BigEndian)
    head.write_bytes(1_i16, IO::ByteFormat::BigEndian) # long loca (u32)
    head.write_bytes(0_i16, IO::ByteFormat::BigEndian)

    hhea = IO::Memory.new
    hhea.write_bytes(0x00010000_u32, IO::ByteFormat::BigEndian)
    hhea.write_bytes(800_i16, IO::ByteFormat::BigEndian)  # ascent
    hhea.write_bytes(-200_i16, IO::ByteFormat::BigEndian) # descent
    hhea.write_bytes(100_i16, IO::ByteFormat::BigEndian)  # lineGap
    hhea.write_bytes(800_u16, IO::ByteFormat::BigEndian)
    11.times { hhea.write_bytes(0_i16, IO::ByteFormat::BigEndian) }
    hhea.write_bytes(3_u16, IO::ByteFormat::BigEndian) # numOfLongHorMetrics = 3

    maxp = IO::Memory.new
    maxp.write_bytes(0x00010000_u32, IO::ByteFormat::BigEndian)
    maxp.write_bytes(3_u16, IO::ByteFormat::BigEndian) # numGlyphs = 3

    hmtx = IO::Memory.new
    [{400_u16, 0_i16}, {320_u16, 80_i16}, {760_u16, 60_i16}].each do |(adv, lsb)|
      hmtx.write_bytes(adv, IO::ByteFormat::BigEndian)
      hmtx.write_bytes(lsb, IO::ByteFormat::BigEndian)
    end

    # Glyph 1 ('I'): 1 contour, 4 on-curve pts: (80,0)->(80,750)->(240,750)->(240,0)
    g1 = IO::Memory.new
    g1.write_bytes(1_i16, IO::ByteFormat::BigEndian)
    [80_i16, 0_i16, 240_i16, 750_i16].each { |v| g1.write_bytes(v, IO::ByteFormat::BigEndian) }
    g1.write_bytes(3_u16, IO::ByteFormat::BigEndian) # endPt = 3
    g1.write_bytes(0_u16, IO::ByteFormat::BigEndian) # insnLen = 0
    4.times { g1.write_byte(0x01_u8) }               # 16-bit delta flags, on-curve
    [80_i16, 0_i16, 160_i16, 0_i16].each { |dx| g1.write_bytes(dx, IO::ByteFormat::BigEndian) }
    [0_i16, 750_i16, 0_i16, -750_i16].each { |dy| g1.write_bytes(dy, IO::ByteFormat::BigEndian) }

    # Glyph 2 ('O'): 2 contours: outer CW (60,0)->(60,750)->(700,750)->(700,0) + inner CCW hole (220,160)->(540,160)->(540,590)->(220,590)
    g2 = IO::Memory.new
    g2.write_bytes(2_i16, IO::ByteFormat::BigEndian)
    [60_i16, 0_i16, 700_i16, 750_i16].each { |v| g2.write_bytes(v, IO::ByteFormat::BigEndian) }
    g2.write_bytes(3_u16, IO::ByteFormat::BigEndian)
    g2.write_bytes(7_u16, IO::ByteFormat::BigEndian)
    g2.write_bytes(0_u16, IO::ByteFormat::BigEndian)
    8.times { g2.write_byte(0x01_u8) }
    [60_i16, 0_i16, 640_i16, 0_i16, -480_i16, 320_i16, 0_i16, -320_i16].each { |dx| g2.write_bytes(dx, IO::ByteFormat::BigEndian) }
    [0_i16, 750_i16, 0_i16, -750_i16, 160_i16, 0_i16, 430_i16, 0_i16].each { |dy| g2.write_bytes(dy, IO::ByteFormat::BigEndian) }

    glyf = IO::Memory.new
    o0 = 0_u32
    o1 = g1.size.to_u32
    glyf.write(g1.to_slice)
    o2 = glyf.size.to_u32
    glyf.write(g2.to_slice)
    o3 = glyf.size.to_u32

    loca = IO::Memory.new
    [o0, o0, o1, o2, o3].each_with_index do |_, _|
    end
    # 3 glyphs -> 4 loca entries: glyph 0 empty [0..0], glyph 1 [0..o1], glyph 2 [o1..o3]
    [0_u32, 0_u32, o1, o3].each { |off| loca.write_bytes(off, IO::ByteFormat::BigEndian) }

    # cmap format 4 mapping 'I' (73) -> 1 and 'O' (79) -> 2
    cmap = IO::Memory.new
    cmap.write_bytes(0_u16, IO::ByteFormat::BigEndian)
    cmap.write_bytes(1_u16, IO::ByteFormat::BigEndian)
    cmap.write_bytes(3_u16, IO::ByteFormat::BigEndian)  # Platform 3
    cmap.write_bytes(1_u16, IO::ByteFormat::BigEndian)  # Encoding 1
    cmap.write_bytes(12_u32, IO::ByteFormat::BigEndian) # Subtable offset
    cmap.write_bytes(4_u16, IO::ByteFormat::BigEndian)  # format 4
    cmap.write_bytes(32_u16, IO::ByteFormat::BigEndian) # length
    cmap.write_bytes(0_u16, IO::ByteFormat::BigEndian)
    cmap.write_bytes(6_u16, IO::ByteFormat::BigEndian) # segCountX2 = 6 (3 segments: 'I', 'O', 0xFFFF)
    cmap.write_bytes(4_u16, IO::ByteFormat::BigEndian)
    cmap.write_bytes(1_u16, IO::ByteFormat::BigEndian)
    cmap.write_bytes(2_u16, IO::ByteFormat::BigEndian)
    [73_u16, 79_u16, 0xFFFF_u16].each { |v| cmap.write_bytes(v, IO::ByteFormat::BigEndian) }
    cmap.write_bytes(0_u16, IO::ByteFormat::BigEndian)
    [73_u16, 79_u16, 0xFFFF_u16].each { |v| cmap.write_bytes(v, IO::ByteFormat::BigEndian) }
    [-72_i16, -77_i16, 1_i16].each { |v| cmap.write_bytes(v, IO::ByteFormat::BigEndian) }
    3.times { cmap.write_bytes(0_u16, IO::ByteFormat::BigEndian) }

    tbls = [
      {"cmap", cmap.to_slice},
      {"glyf", glyf.to_slice},
      {"head", head.to_slice},
      {"hhea", hhea.to_slice},
      {"hmtx", hmtx.to_slice},
      {"loca", loca.to_slice},
      {"maxp", maxp.to_slice},
    ]

    sfnt = IO::Memory.new
    sfnt.write_bytes(0x00010000_u32, IO::ByteFormat::BigEndian)
    sfnt.write_bytes(tbls.size.to_u16, IO::ByteFormat::BigEndian)
    sfnt.write_bytes(64_u16, IO::ByteFormat::BigEndian)
    sfnt.write_bytes(2_u16, IO::ByteFormat::BigEndian)
    sfnt.write_bytes(48_u16, IO::ByteFormat::BigEndian)

    cur_off = 12 + tbls.size * 16
    tbls.each do |(tag, data)|
      sfnt.write(tag.to_slice)
      sfnt.write_bytes(0_u32, IO::ByteFormat::BigEndian)
      sfnt.write_bytes(cur_off.to_u32, IO::ByteFormat::BigEndian)
      sfnt.write_bytes(data.size.to_u32, IO::ByteFormat::BigEndian)
      cur_off += (data.size + 3) & ~3
    end
    tbls.each do |(_, data)|
      sfnt.write(data)
      pad = ((data.size + 3) & ~3) - data.size
      pad.times { sfnt.write_byte(0_u8) }
    end

    fnt = Citrine::Importers::FontImporter.import_ttf(sfnt.to_slice, point_size: 20, name: "synth_ttf")
    gi = fnt['I']
    go = fnt['O']
    go.width.should be > gi.width
    go.xadvance.should be > gi.xadvance

    # Verify 'O' has opaque stroke pixels on its left edge and a transparent hole in its interior center!
    ox = (go.u0 * fnt.atlas_width).round.to_i
    oy = (go.v0 * fnt.atlas_height).round.to_i
    mid_y = oy + go.height // 2
    left_stroke = fnt.atlas_pixels[mid_y * fnt.atlas_width + ox + 1]
    hole_center = fnt.atlas_pixels[mid_y * fnt.atlas_width + ox + go.width // 2]
    left_stroke.should be > 200_u8
    hole_center.should eq(0_u8)
  end

  it "detects native pixel-font point sizes, applies per-face FallbackFontSpec chains, normalizes NFC & Shift-JIS wave-dash aliases, and trims dead top rows" do
    fonts_dir = "examples/advanced/01_optical_music_player/assets/fonts"
    m3x6_path = File.join(fonts_dir, "m3x6.ttf")
    boutique_path = File.join(fonts_dir, "BoutiqueBitmap9x9.ttf")
    ark_path = File.join(fonts_dir, "ark-pixel-10px-monospaced-latin.ttf")
    vonwaon_path = File.join(fonts_dir, "VonwaonBitmap-16px.ttf")

    File.file?(m3x6_path).should be_true
    File.file?(boutique_path).should be_true
    File.file?(ark_path).should be_true
    File.file?(vonwaon_path).should be_true

    m3x6_bytes = File.read(m3x6_path).to_slice
    boutique_bytes = File.read(boutique_path).to_slice
    ark_bytes = File.read(ark_path).to_slice
    vonwaon_bytes = File.read(vonwaon_path).to_slice

    # Verify native 1x pixel-grid auto-detection
    Citrine::Importers::FontImporter.detect_native_pixel_size(m3x6_bytes).should eq(16)
    Citrine::Importers::FontImporter.detect_native_pixel_size(boutique_bytes).should eq(10)
    Citrine::Importers::FontImporter.detect_native_pixel_size(ark_bytes).should eq(10)
    Citrine::Importers::FontImporter.detect_native_pixel_size(vonwaon_bytes).should eq(16)

    # Verify normalize_pixel_metrics trims m3x6's blank top padding and FallbackFontSpec supplies Unicode symbols ('•', '▲')
    micro = Citrine::Importers::FontImporter.import_unicode_ttf(
      m3x6_bytes,
      point_size: 16,
      name: "m3x6_micro",
      presets: [:ascii, :punctuation, :symbols],
      corpus: "32KHZ • ▲ ■ ±10S",
      fallback_specs: [
        Citrine::Importers::FallbackFontSpec.new(ark_bytes, point_size: 10, pixel_snap: true),
      ],
      pixel_snap: true,
      normalize_pixel_metrics: true
    )
    micro['A'].xadvance.should eq(4)
    micro['0'].xadvance.should eq(4)
    micro.line_height.should be <= 12
    micro.has_key?('•'.ord).should be_true
    micro.has_key?('▲'.ord).should be_true

    # Verify NFD corpus ("e\u0301" and "カ\u3099") composes to NFC ('é', 'ガ') and Shift-JIS wave dash U+301C <-> U+FF5E resolves
    nfd_corpus = "Cafe\u0301 カ\u3099ンダム 〜 ～"
    body = Citrine::Importers::FontImporter.import_unicode_ttf(
      boutique_bytes,
      point_size: 10,
      name: "boutique_10",
      presets: [:ascii],
      corpus: nfd_corpus,
      fallback_specs: [
        Citrine::Importers::FallbackFontSpec.new(ark_bytes, point_size: 10, pixel_snap: true),
      ],
      pixel_snap: true,
      normalize_pixel_metrics: true
    )
    body.has_key?('é'.ord).should be_true
    body.has_key?('ガ'.ord).should be_true
    body.has_key?(0x301C).should be_true
    body.has_key?(0xFF5E).should be_true
    body['A'].xadvance.should eq(6)
    body['ガ'.ord].xadvance.should eq(10)
  end

  it "rasterizes OpenType PostScript CFF (OTTO) Type 2 Charstring outlines and unwraps WOFF 1.0 zlib SFNTs" do
    # Build a valid OpenType 'OTTO' SFNT with a real 'CFF ' v1 table containing Type 2 charstrings:
    # GID 0 (.notdef), GID 1 ('I': stem), GID 2 ('O': outer rect + inner CCW hole + cubic curve top)
    encode_t2_int = ->(io : IO::Memory, v : Int32) {
      if v >= -107 && v <= 107
        io.write_byte((v + 139).to_u8)
      elsif v >= -32768 && v <= 32767
        io.write_byte(28_u8)
        io.write_bytes(v.to_i16, IO::ByteFormat::BigEndian)
      end
    }

    build_cff_index = ->(items : Array(Bytes)) : Bytes {
      idx_io = IO::Memory.new
      idx_io.write_bytes(items.size.to_u16, IO::ByteFormat::BigEndian)
      if items.empty?
        return idx_io.to_slice
      end
      idx_io.write_byte(2_u8) # offSize = 2
      off = 1_u16
      idx_io.write_bytes(off, IO::ByteFormat::BigEndian)
      items.each do |it|
        off += it.size.to_u16
        idx_io.write_bytes(off, IO::ByteFormat::BigEndian)
      end
      items.each { |it| idx_io.write(it) }
      idx_io.to_slice
    }

    # CharStrings:
    # GID 0 (.notdef): endchar (14)
    cs0 = Bytes[14_u8]
    # GID 1 ('I'): rmoveto(100, 0), hlineto(150), vlineto(700), hlineto(-150), endchar
    cs1_io = IO::Memory.new
    encode_t2_int.call(cs1_io, 100); encode_t2_int.call(cs1_io, 0); cs1_io.write_byte(21_u8) # rmoveto
    encode_t2_int.call(cs1_io, 150); cs1_io.write_byte(6_u8)                                 # hlineto
    encode_t2_int.call(cs1_io, 700); cs1_io.write_byte(7_u8)                                 # vlineto
    encode_t2_int.call(cs1_io, -150); cs1_io.write_byte(6_u8)                                # hlineto
    cs1_io.write_byte(14_u8)                                                                 # endchar

    # GID 2 ('O'): outer CW box (50,0)->(50,550)->rrcurveto(0,150, 600,0, 0,-150)->(650,0) + inner CCW hole (200,150)->(500,150)->(500,500)->(200,500)
    cs2_io = IO::Memory.new
    encode_t2_int.call(cs2_io, 50); encode_t2_int.call(cs2_io, 0); cs2_io.write_byte(21_u8) # rmoveto (50,0)
    encode_t2_int.call(cs2_io, 550); cs2_io.write_byte(4_u8)                                # vmoveto? No, vlineto is 7!
    cs2_io.clear
    encode_t2_int.call(cs2_io, 50); encode_t2_int.call(cs2_io, 0); cs2_io.write_byte(21_u8)       # rmoveto (50,0)
    encode_t2_int.call(cs2_io, 550); cs2_io.write_byte(7_u8)                                      # vlineto -> (50,550)
    [0, 180, 600, 0, 0, -180].each { |d| encode_t2_int.call(cs2_io, d) }; cs2_io.write_byte(8_u8) # rrcurveto -> (650,550)
    encode_t2_int.call(cs2_io, -550); cs2_io.write_byte(7_u8)                                     # vlineto -> (650,0)
    encode_t2_int.call(cs2_io, -600); cs2_io.write_byte(6_u8)                                     # hlineto -> (50,0)
    # Inner CCW hole starting at relative (+150, +150) -> (200,150)
    encode_t2_int.call(cs2_io, 150); encode_t2_int.call(cs2_io, 150); cs2_io.write_byte(21_u8) # rmoveto (200,150)
    encode_t2_int.call(cs2_io, 300); cs2_io.write_byte(6_u8)                                   # hlineto -> (500,150)
    encode_t2_int.call(cs2_io, 350); cs2_io.write_byte(7_u8)                                   # vlineto -> (500,500)
    encode_t2_int.call(cs2_io, -300); cs2_io.write_byte(6_u8)                                  # hlineto -> (200,500)
    cs2_io.write_byte(14_u8)                                                                   # endchar

    charstrings_idx = build_cff_index.call([cs0, cs1_io.to_slice, cs2_io.to_slice])
    name_idx = build_cff_index.call(["SynthCFF".to_slice])
    str_idx = build_cff_index.call([] of Bytes)
    gsubr_idx = build_cff_index.call([] of Bytes)

    # Top DICT needs operator 17 (CharStrings offset from start of CFF table) using fixed 5-byte 32-bit int (29 + i32)
    top_dict_body = Bytes[29_u8, 0_u8, 0_u8, 0_u8, 0_u8, 17_u8]
    top_idx_tmp = build_cff_index.call([top_dict_body])
    cs_offset = 4 + name_idx.size + top_idx_tmp.size + str_idx.size + gsubr_idx.size
    td_io = IO::Memory.new
    td_io.write_byte(29_u8)
    td_io.write_bytes(cs_offset.to_i32, IO::ByteFormat::BigEndian)
    td_io.write_byte(17_u8)
    top_idx = build_cff_index.call([td_io.to_slice])

    cff_tbl = IO::Memory.new
    cff_tbl.write(Bytes[1_u8, 0_u8, 4_u8, 2_u8]) # CFF v1.0 header
    cff_tbl.write(name_idx)
    cff_tbl.write(top_idx)
    cff_tbl.write(str_idx)
    cff_tbl.write(gsubr_idx)
    cff_tbl.write(charstrings_idx)

    head = IO::Memory.new
    head.write_bytes(0x00010000_u32, IO::ByteFormat::BigEndian)
    head.write_bytes(0x00010000_u32, IO::ByteFormat::BigEndian)
    head.write_bytes(0_u32, IO::ByteFormat::BigEndian)
    head.write_bytes(0x5F0F3CF5_u32, IO::ByteFormat::BigEndian)
    head.write_bytes(0_u16, IO::ByteFormat::BigEndian)
    head.write_bytes(1000_u16, IO::ByteFormat::BigEndian)
    16.times { head.write_byte(0_u8) }
    [0_i16, -200_i16, 800_i16, 800_i16].each { |v| head.write_bytes(v, IO::ByteFormat::BigEndian) }
    head.write_bytes(0_u16, IO::ByteFormat::BigEndian)
    head.write_bytes(8_u16, IO::ByteFormat::BigEndian)
    [2_i16, 0_i16, 0_i16].each { |v| head.write_bytes(v, IO::ByteFormat::BigEndian) }

    hhea = IO::Memory.new
    hhea.write_bytes(0x00010000_u32, IO::ByteFormat::BigEndian)
    hhea.write_bytes(800_i16, IO::ByteFormat::BigEndian)
    hhea.write_bytes(-200_i16, IO::ByteFormat::BigEndian)
    hhea.write_bytes(100_i16, IO::ByteFormat::BigEndian)
    hhea.write_bytes(800_u16, IO::ByteFormat::BigEndian)
    11.times { hhea.write_bytes(0_i16, IO::ByteFormat::BigEndian) }
    hhea.write_bytes(3_u16, IO::ByteFormat::BigEndian)

    maxp = IO::Memory.new
    maxp.write_bytes(0x00005000_u32, IO::ByteFormat::BigEndian) # CFF maxp v0.5
    maxp.write_bytes(3_u16, IO::ByteFormat::BigEndian)

    hmtx = IO::Memory.new
    [{400_u16, 0_i16}, {350_u16, 100_i16}, {700_u16, 50_i16}].each do |(adv, lsb)|
      hmtx.write_bytes(adv, IO::ByteFormat::BigEndian)
      hmtx.write_bytes(lsb, IO::ByteFormat::BigEndian)
    end

    cmap = IO::Memory.new
    cmap.write_bytes(0_u16, IO::ByteFormat::BigEndian)
    cmap.write_bytes(1_u16, IO::ByteFormat::BigEndian)
    cmap.write_bytes(3_u16, IO::ByteFormat::BigEndian)
    cmap.write_bytes(1_u16, IO::ByteFormat::BigEndian)
    cmap.write_bytes(12_u32, IO::ByteFormat::BigEndian)
    cmap.write_bytes(4_u16, IO::ByteFormat::BigEndian)
    cmap.write_bytes(32_u16, IO::ByteFormat::BigEndian)
    cmap.write_bytes(0_u16, IO::ByteFormat::BigEndian)
    cmap.write_bytes(6_u16, IO::ByteFormat::BigEndian)
    cmap.write_bytes(4_u16, IO::ByteFormat::BigEndian)
    cmap.write_bytes(1_u16, IO::ByteFormat::BigEndian)
    cmap.write_bytes(2_u16, IO::ByteFormat::BigEndian)
    [73_u16, 79_u16, 0xFFFF_u16].each { |v| cmap.write_bytes(v, IO::ByteFormat::BigEndian) }
    cmap.write_bytes(0_u16, IO::ByteFormat::BigEndian)
    [73_u16, 79_u16, 0xFFFF_u16].each { |v| cmap.write_bytes(v, IO::ByteFormat::BigEndian) }
    [-72_i16, -77_i16, 1_i16].each { |v| cmap.write_bytes(v, IO::ByteFormat::BigEndian) }
    3.times { cmap.write_bytes(0_u16, IO::ByteFormat::BigEndian) }

    tbls = [
      {"CFF ", cff_tbl.to_slice},
      {"cmap", cmap.to_slice},
      {"head", head.to_slice},
      {"hhea", hhea.to_slice},
      {"hmtx", hmtx.to_slice},
      {"maxp", maxp.to_slice},
    ]

    otf = IO::Memory.new
    otf.write("OTTO".to_slice)
    otf.write_bytes(tbls.size.to_u16, IO::ByteFormat::BigEndian)
    otf.write_bytes(64_u16, IO::ByteFormat::BigEndian)
    otf.write_bytes(2_u16, IO::ByteFormat::BigEndian)
    otf.write_bytes(32_u16, IO::ByteFormat::BigEndian)
    cur_off = 12 + tbls.size * 16
    tbls.each do |(tag, data)|
      otf.write(tag.to_slice)
      otf.write_bytes(0_u32, IO::ByteFormat::BigEndian)
      otf.write_bytes(cur_off.to_u32, IO::ByteFormat::BigEndian)
      otf.write_bytes(data.size.to_u32, IO::ByteFormat::BigEndian)
      cur_off += (data.size + 3) & ~3
    end
    tbls.each do |(_, data)|
      otf.write(data)
      (((data.size + 3) & ~3) - data.size).times { otf.write_byte(0_u8) }
    end

    otf_bytes = otf.to_slice
    Citrine::Importers::FontImporter.cff_only?(otf_bytes).should be_true
    Citrine::Importers::FontImporter.cff2_only?(otf_bytes).should be_false

    cff_font = Citrine::Importers::FontImporter.import_ttf(otf_bytes, point_size: 20, name: "synth_cff")
    cff_font['O'].width.should be > cff_font['I'].width
    ox = (cff_font['O'].u0 * cff_font.atlas_width).round.to_i
    oy = (cff_font['O'].v0 * cff_font.atlas_height).round.to_i
    mid_y = oy + (cff_font['O'].height * 2) // 3
    cff_font.atlas_pixels[mid_y * cff_font.atlas_width + ox + 1].should be > 180_u8
    cff_font.atlas_pixels[mid_y * cff_font.atlas_width + ox + cff_font['O'].width // 2].should eq(0_u8)

    # Wrap the OTTO CFF SFNT inside a zlib-compressed WOFF 1.0 container and verify transparent import!
    woff = IO::Memory.new
    woff.write("wOFF".to_slice)
    woff.write("OTTO".to_slice)
    comp_tables = tbls.map do |(tag, raw_d)|
      zbuf = IO::Memory.new
      Compress::Zlib::Writer.open(zbuf) { |zw| zw.write(raw_d) }
      comp = zbuf.size < raw_d.size ? zbuf.to_slice : raw_d
      {tag, comp, raw_d}
    end
    woff_hdr_len = 44 + comp_tables.size * 20
    woff_tot = woff_hdr_len + comp_tables.sum { |(_, c, _)| (c.size + 3) & ~3 }
    woff.write_bytes(woff_tot.to_u32, IO::ByteFormat::BigEndian)
    woff.write_bytes(comp_tables.size.to_u16, IO::ByteFormat::BigEndian)
    woff.write_bytes(0_u16, IO::ByteFormat::BigEndian)
    woff.write_bytes(otf_bytes.size.to_u32, IO::ByteFormat::BigEndian)
    woff.write_bytes(1_u16, IO::ByteFormat::BigEndian)
    woff.write_bytes(0_u16, IO::ByteFormat::BigEndian)
    5.times { woff.write_bytes(0_u32, IO::ByteFormat::BigEndian) }
    woff_cur = woff_hdr_len
    comp_tables.each do |(tag, comp, raw_d)|
      woff.write(tag.to_slice)
      woff.write_bytes(woff_cur.to_u32, IO::ByteFormat::BigEndian)
      woff.write_bytes(comp.size.to_u32, IO::ByteFormat::BigEndian)
      woff.write_bytes(raw_d.size.to_u32, IO::ByteFormat::BigEndian)
      woff.write_bytes(0_u32, IO::ByteFormat::BigEndian)
      woff_cur += (comp.size + 3) & ~3
    end
    comp_tables.each do |(_, comp, _)|
      woff.write(comp)
      (((comp.size + 3) & ~3) - comp.size).times { woff.write_byte(0_u8) }
    end

    woff_bytes = woff.to_slice
    Citrine::Importers::FontFormatsExt.woff1?(woff_bytes).should be_true
    woff_font = Citrine::Importers::FontImporter.import_unicode_ttf(woff_bytes, point_size: 20, name: "synth_woff", presets: [:ascii])
    woff_font['O'].width.should eq(cff_font['O'].width)
    woff_font['I'].width.should eq(cff_font['I'].width)
  end

  it "imports BDF, Unifont HEX, BitFontMaker2 JSON, black-RGB alpha BMFont sheets, and GB Studio #FF00FF grid PNGs" do
    # 1. Adobe / X11 BDF
    bdf_src = <<-BDF
    STARTFONT 2.1
    FONT -Test-Pixel-Medium-R-Normal--8-80-75-75-C-60-ISO10646-1
    SIZE 8 75 75
    FONTBOUNDINGBOX 6 8 0 -1
    STARTPROPERTIES 2
    FONT_ASCENT 7
    FONT_DESCENT 1
    ENDPROPERTIES
    CHARS 2
    STARTCHAR A
    ENCODING 65
    SWIDTH 600 0
    DWIDTH 6 0
    BBX 5 7 0 0
    BITMAP
    70
    88
    88
    F8
    88
    88
    88
    ENDCHAR
    STARTCHAR Euro
    ENCODING 8364
    SWIDTH 600 0
    DWIDTH 6 0
    BBX 5 7 0 0
    BITMAP
    38
    40
    F0
    40
    F0
    40
    38
    ENDCHAR
    ENDFONT
    BDF
    bdf_font = Citrine::Importers::FontFormatsExt.import_bdf(bdf_src, "test_bdf")
    bdf_font.has_key?('A').should be_true
    bdf_font.has_key?(0x20AC).should be_true # '€'
    bdf_font.has_key?(32).should be_true     # Synthesized space
    bdf_font['A'].width.should eq(5)
    bdf_font['A'].xadvance.should eq(6)

    # 2. GNU Unifont .hex (halfwidth 8x16 'A' + fullwidth 16x16 'あ')
    hex_src = "0041:0000000018242442427E424242420000\n3042:0000010001007FFE01000FF01108210423042504190800F00000000000000000\n"
    hex_font = Citrine::Importers::FontFormatsExt.import_unifont_hex(hex_src, "test_hex")
    hex_font['A'].xadvance.should eq(8)
    hex_font['あ'.ord].xadvance.should eq(16)
    String.new(hex_font.to_cbf[0, 4]).should eq("CBF2")

    # 3. BitFontMaker2 decimal-codepoint JSON (with Latin + Cyrillic 'Д' = 1044)
    bfm_json = %({"name":"MiniPixel","65":[0,14,17,17,31,17,17,0],"1044":[0,12,18,18,18,63,33,0]})
    json_font = Citrine::Importers::FontFormatsExt.import_bitmap_json(bfm_json, "mini_json")
    json_font.name.should eq("MiniPixel")
    json_font['A'].width.should eq(5)
    json_font['Д'.ord].width.should eq(6)

    # 4. Black-RGB + Alpha-channel BMFont page (verifies opaque (0,0,0,255) glyph strokes are NOT lost!)
    rgba_black_alpha = Bytes.new(16 * 16 * 4, 0_u8)
    # Paint a 4x5 black-RGB opaque stroke block at (2, 2)
    5.times do |py|
      4.times do |px|
        si = ((2 + py) * 16 + (2 + px)) * 4
        rgba_black_alpha[si + 3] = 255_u8 # RGB=(0,0,0), A=255
      end
    end
    black_fnt_txt = "info face=\"AntBlack\" size=32\ncommon lineHeight=8 base=6 scaleW=16 scaleH=16 pages=1\nchar id=65 x=2 y=2 width=4 height=5 xoffset=0 yoffset=1 xadvance=5 page=0\n"
    blk_font = Citrine::Importers::FontFormatsExt.finalize_bitmap_font_defaults!(
      Citrine::Importers::FontImporter.import_fnt(black_fnt_txt, "ant_black", rgba_black_alpha, 16, 16)
    )
    blk_font.size.should eq(8) # Normalized bogus size=32 -> lineHeight=8
    blk_font.has_key?(32).should be_true
    blk_font.atlas_pixels[3 * 64 + 3].should eq(255_u8)

    # 5. GB Studio 128x112 (16x14 of 8x8 cells) PNG grid sheet with DMG light-green bg & #FF00FF variable-width marker!
    w = 128
    h = 112
    gbs_rgba = Bytes.new(w * h * 4, 0_u8)
    (w * h).times do |i|
      gbs_rgba[i * 4] = 224_u8
      gbs_rgba[i * 4 + 1] = 248_u8
      gbs_rgba[i * 4 + 2] = 207_u8
      gbs_rgba[i * 4 + 3] = 255_u8
    end
    # Cell 33 ('A' = ASCII 65 -> cell index 33 = row 2, col 1 -> x0=8, y0=16):
    # Paint dark DMG ink (7,24,33) in cols 0..3 and #FF00FF magenta cutoff in cols 5..7 -> variable width = 5px!
    8.times do |ly|
      8.times do |lx|
        si = ((16 + ly) * w + (8 + lx)) * 4
        if lx >= 5
          gbs_rgba[si] = 255_u8; gbs_rgba[si + 1] = 0_u8; gbs_rgba[si + 2] = 255_u8
        elsif lx <= 3 && ly >= 1 && ly <= 6
          gbs_rgba[si] = 7_u8; gbs_rgba[si + 1] = 24_u8; gbs_rgba[si + 2] = 33_u8
        end
      end
    end

    # Encode minimal valid RGBA8 PNG in pure Crystal
    png_chunk = ->(io : IO::Memory, tag : String, body : Bytes) {
      io.write_bytes(body.size.to_u32, IO::ByteFormat::BigEndian)
      io.write(tag.to_slice)
      io.write(body)
      crc_in = IO::Memory.new(4 + body.size)
      crc_in.write(tag.to_slice)
      crc_in.write(body)
      io.write_bytes(Digest::CRC32.checksum(crc_in.to_slice), IO::ByteFormat::BigEndian)
    }
    raw_scanlines = IO::Memory.new((w * 4 + 1) * h)
    h.times do |ry|
      raw_scanlines.write_byte(0_u8) # Filter 0 (None)
      raw_scanlines.write(gbs_rgba[ry * w * 4, w * 4])
    end
    z_idat = IO::Memory.new
    Compress::Zlib::Writer.open(z_idat) { |zw| zw.write(raw_scanlines.to_slice) }
    ihdr = IO::Memory.new(13)
    ihdr.write_bytes(w.to_u32, IO::ByteFormat::BigEndian)
    ihdr.write_bytes(h.to_u32, IO::ByteFormat::BigEndian)
    ihdr.write(Bytes[8_u8, 6_u8, 0_u8, 0_u8, 0_u8]) # 8-bit RGBA
    png_io = IO::Memory.new
    png_io.write(Bytes[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    png_chunk.call(png_io, "IHDR", ihdr.to_slice)
    png_chunk.call(png_io, "IDAT", z_idat.to_slice)
    png_chunk.call(png_io, "IEND", Bytes.empty)

    tmp_png = File.join(Dir.tempdir, "citrine_spec_gb_studio_varw.png")
    File.write(tmp_png, png_io.to_slice)
    begin
      Citrine::Importers::FontImporter.supported_font_file?(tmp_png).should be_true
      gbs_font = Citrine::Importers::FontImporter.import_font_file(tmp_png)
      gbs_font['A'].width.should eq(5)
      gbs_font['A'].xadvance.should eq(5)
    ensure
      File.delete(tmp_png) if File.exists?(tmp_png)
    end
  end
end
