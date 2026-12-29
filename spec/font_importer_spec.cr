require "./spec_helper"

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
    fonts_dir = "examples/10_cd_player/assets/fonts"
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
end
