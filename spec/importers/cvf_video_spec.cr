require "../spec_helper"
require "../../src/citrine/importers/cvf_encoder"

describe "CVF1 Sector-Interleaved PS2 Video + SPU2 ADPCM Encoder" do
  it "encodes multi-frame PSMT8 video + ADPCM audio into O(1) 2048B sector-aligned frames with CSM1 CLUT swizzling" do
    w = 64
    h = 64
    frames = Array(Citrine::Importers::TextureAsset).new
    6.times do |fi|
      pal = Bytes.new(1024, 0_u8)
      256.times do |ci|
        pal[ci * 4] = ((ci + fi * 17) & 0xFF).to_u8
        pal[ci * 4 + 1] = ((ci * 3) & 0xFF).to_u8
        pal[ci * 4 + 2] = (255 - ci).to_u8
        pal[ci * 4 + 3] = ci == 0 ? 0_u8 : 255_u8
      end
      pix = Bytes.new(w * h) { |pi| ((pi + fi * 9) & 0xFF).to_u8 }
      frames << Citrine::Importers::TextureAsset.new(w, h, Citrine::Importers::GSColorFormat::PSMT8, pix, pal)
    end

    # Synthetic 22,050 Hz sine-like PCM soundtrack (~0.4s = 8,820 samples)
    pcm = Array(Int16).new(8820) { |si| (((si * 37) % 16000) - 8000).to_i16 }
    snd = Citrine::Importers::SoundAsset.new(22050, 1, 16, pcm)

    cvf = Citrine::Importers::CvfEncoder.encode(frames, fps: 15, sound: snd, loop_video: true)
    (cvf.size % 2048).should eq(0)

    hdr = Citrine::Importers::CvfEncoder.read_header(cvf)
    hdr.version.should eq(1_u16)
    hdr.width.should eq(64_u16)
    hdr.height.should eq(64_u16)
    hdr.fps.should eq(15_u16)
    hdr.psm.should eq(0x13_u8)
    hdr.frame_count.should eq(6_u32)
    (hdr.flags & Citrine::Importers::CvfEncoder::FLAG_HAS_AUDIO).should_not eq(0_u16)
    (hdr.flags & Citrine::Importers::CvfEncoder::FLAG_LOOP).should_not eq(0_u16)
    (hdr.audio_slot_bytes % 16).should eq(0_u32)
    hdr.clut_bytes.should eq(1024_u32)
    hdr.pixel_bytes.should eq((w * h).to_u32)

    stride = hdr.sectors_per_frame.to_i * 2048
    cvf.size.should eq(2048 + 6 * stride)

    # Verify O(1) random frame offset & CSM1 CLUT swizzling (entry 8 swaps with entry 16!)
    6.times do |fi|
      f_off = 2048 + fi * stride
      String.new(cvf[f_off, 4]).should eq("FRAM")
      f_idx = IO::Memory.new(cvf[f_off + 4, 4]).read_bytes(UInt32, IO::ByteFormat::LittleEndian)
      aud_len = IO::Memory.new(cvf[f_off + 8, 4]).read_bytes(UInt32, IO::ByteFormat::LittleEndian)
      f_idx.should eq(fi.to_u32)
      aud_len.should be >= 16_u32

      # Verify SPU2 ADPCM end-flag (bit 0 = 0x01) on last 16B block of frame's audio slice
      (cvf[f_off + 16 + aud_len.to_i - 15] & 0x01_u8).should eq(0x01_u8)

      # Verify CSM1 swizzle: logical index 8 is stored at physical slot 16 (`16 * 4 = 64`), with GS alpha 0x80
      clut_off = f_off + 16 + hdr.audio_slot_bytes.to_i
      expected_r8 = ((8 + fi * 17) & 0xFF).to_u8
      cvf[clut_off + 16 * 4].should eq(expected_r8)
      cvf[clut_off + 16 * 4 + 3].should eq(0x80_u8)

      # Verify texels match frame `fi`
      pix_off = clut_off + 1024
      cvf[pix_off].should eq(((0 + fi * 9) & 0xFF).to_u8)
      cvf[pix_off + 123].should eq(((123 + fi * 9) & 0xFF).to_u8)
    end
  end
end
