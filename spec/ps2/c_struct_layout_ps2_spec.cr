require "../spec_helper"
require "file_utils"
require "../../src/citrine/spec/ps2_spec"

describe "Citrine PS2 Hardware C-ABI Struct, @[Packed], Union & Inline T[N] Array Layout Suite" do
  it "matches Clang MIPS O32 struct/union/packed/array layouts byte-for-byte without R5900 alignment traps" do
    tmp_dir = File.join(Dir.tempdir, "citrine_ps2_c_layout_#{Random::Secure.hex(4)}")
    c_dir = File.join(tmp_dir, "c_src")
    Dir.mkdir_p(c_dir)

    begin
      File.write(File.join(c_dir, "layout_suite.c"), <<-C)
        #include <stdint.h>
        #include <stddef.h>
        #include <string.h>

        typedef struct NaturalRecord {
          uint8_t tag;
          int32_t count;
          int16_t flags;
          double timestamp;
        } NaturalRecord;

        typedef struct __attribute__((packed)) PackedTelemetry {
          uint8_t magic;       /* off 0 */
          uint16_t seq;        /* off 1 (odd!) */
          uint32_t crc;        /* off 3 (odd!) */
          int16_t temp_c;      /* off 7 (odd!) */
          float voltage;       /* off 9 (odd!) */
        } PackedTelemetry;     /* total = 13 bytes, align = 1 */

        typedef struct SmallPair {
          int32_t x;
          int32_t y;
        } SmallPair;

        typedef struct BigBox {
          int32_t a;
          int32_t b;
          int32_t c;
          int32_t d;
          int32_t e;
          int32_t f;
        } BigBox;

        typedef struct EnvelopeFrame {
          PackedTelemetry hdr;
          char label[10];
          int32_t samples[4];
          SmallPair anchors[2];
        } EnvelopeFrame;

        int32_t c_natural_sizeof(void) { return (int32_t)sizeof(NaturalRecord); }
        int32_t c_natural_ts_offset(void) { return (int32_t)offsetof(NaturalRecord, timestamp); }
        int32_t c_packed_sizeof(void) { return (int32_t)sizeof(PackedTelemetry); }
        int32_t c_envelope_sizeof(void) { return (int32_t)sizeof(EnvelopeFrame); }

        double c_read_natural(const NaturalRecord *r) {
          return (double)r->tag + (double)r->count + (double)r->flags + r->timestamp;
        }

        uint32_t c_mutate_packed(PackedTelemetry *p) {
          uint32_t prev = ((uint32_t)p->magic << 24) ^ ((uint32_t)p->seq << 8) ^ p->crc;
          p->seq = (uint16_t)(p->seq + 5u);
          p->temp_c = (int16_t)(p->temp_c - 12);
          p->voltage = p->voltage * 2.0f;
          return prev;
        }

        void c_fill_envelope(EnvelopeFrame *env) {
          memset(env, 0, sizeof(*env));
          env->hdr.magic = 0xA5u;
          env->hdr.seq = 513u;
          env->hdr.crc = 0x12345678u;
          env->hdr.temp_c = -45;
          env->hdr.voltage = 3.25f;
          memcpy(env->label, "SPU2-RING", 9);
          env->label[9] = 0;
          env->samples[0] = 10;
          env->samples[1] = -20;
          env->samples[2] = 35;
          env->samples[3] = 75;
          env->anchors[0].x = 4;
          env->anchors[0].y = 8;
          env->anchors[1].x = 15;
          env->anchors[1].y = 16;
        }

        /* By-value small struct (8B -> $a0/$a1, returned in $v0/$v1) */
        SmallPair c_add_small_pair(SmallPair p, int32_t dx, int32_t dy) {
          SmallPair out;
          out.x = p.x + dx;
          out.y = p.y + dy;
          return out;
        }

        /* By-value >16B struct (hidden sret pointer in $a0) */
        BigBox c_scale_big_box(BigBox in_box, int32_t mult) {
          BigBox out;
          out.a = in_box.a * mult;
          out.b = in_box.b * mult;
          out.c = in_box.c * mult;
          out.d = in_box.d * mult;
          out.e = in_box.e * mult;
          out.f = in_box.f * mult;
          return out;
        }
      C

      main_cr = File.join(tmp_dir, "main.cr")
      File.write(main_cr, <<-CR)
        boot_screen false

        @[Link(sources: ["c_src/layout_suite.c"], cflags: "-O2")]
        lib LibLayoutPs2
          struct NaturalRecord
            tag : UInt8
            count : Int32
            flags : Int16
            timestamp : Float64
          end

          @[Packed]
          struct PackedTelemetry
            magic : UInt8
            seq : UInt16
            crc : UInt32
            temp_c : Int16
            voltage : Float32
          end

          union PunWord
            f : Float32
            u : UInt32
            b : UInt8[4]
          end

          struct SmallPair
            x : Int32
            y : Int32
          end

          struct BigBox
            a : Int32
            b : Int32
            c : Int32
            d : Int32
            e : Int32
            f : Int32
          end

          struct EnvelopeFrame
            hdr : PackedTelemetry
            label : UInt8[10]
            samples : Int32[4]
            anchors : SmallPair[2]
          end

          fun natural_sizeof = c_natural_sizeof : Int32
          fun natural_ts_offset = c_natural_ts_offset : Int32
          fun packed_sizeof = c_packed_sizeof : Int32
          fun envelope_sizeof = c_envelope_sizeof : Int32
          fun read_natural = c_read_natural(r : NaturalRecord*) : Float64
          fun mutate_packed = c_mutate_packed(p : PackedTelemetry*) : UInt32
          fun fill_envelope = c_fill_envelope(env : EnvelopeFrame*) : Void
          fun add_small_pair = c_add_small_pair(p : SmallPair, dx : Int32, dy : Int32) : SmallPair
          fun scale_big_box = c_scale_big_box(in_box : BigBox, mult : Int32) : BigBox
        end

        Test.init("c_struct_layout_ps2")

        # 1. sizeof / alignof / offsetof parity against Clang MIPS O32
        Test.assert_equal(LibLayoutPs2.natural_sizeof, sizeof(LibLayoutPs2::NaturalRecord), "NaturalRecord sizeof == 24")
        Test.assert_equal(8, alignof(LibLayoutPs2::NaturalRecord), "NaturalRecord alignof == 8")
        Test.assert_equal(LibLayoutPs2.natural_ts_offset, offsetof(LibLayoutPs2::NaturalRecord, @timestamp), "NaturalRecord timestamp offset == 16")
        Test.assert_equal(LibLayoutPs2.packed_sizeof, sizeof(LibLayoutPs2::PackedTelemetry), "PackedTelemetry sizeof == 13")
        Test.assert_equal(1, alignof(LibLayoutPs2::PackedTelemetry), "PackedTelemetry alignof == 1")
        Test.assert_equal(3, offsetof(LibLayoutPs2::PackedTelemetry, @crc), "PackedTelemetry @crc odd offset == 3")
        Test.assert_equal(LibLayoutPs2.envelope_sizeof, sizeof(LibLayoutPs2::EnvelopeFrame), "EnvelopeFrame sizeof parity")

        nat = LibLayoutPs2::NaturalRecord.new
        nat.tag = 7_u8
        nat.count = 1000
        nat.flags = -10_i16
        nat.timestamp = 3.5_f64
        nat_sum = (LibLayoutPs2.read_natural(pointerof(nat)) * 10.0_f64).round.to_i
        Test.assert_equal(10005, nat_sum, "NaturalRecord 8B-aligned double read in C")

        # 2. @[Packed] unaligned reads & writes on R5900 (zero AdEL/AdES traps!)
        pk = LibLayoutPs2::PackedTelemetry.new
        pk.magic = 0x12_u8
        pk.seq = 0x3456_u16
        pk.crc = 0x789A_BCDE_u32
        pk.temp_c = -100_i16
        pk.voltage = 1.5_f32
        prev_hash = LibLayoutPs2.mutate_packed(pointerof(pk))
        Test.assert_equal(0x12345600_u32 ^ 0x789A_BCDE_u32, prev_hash, "C read unaligned @[Packed] fields")
        Test.assert_equal(0x345B_u16, pk.seq, "Crystal read mutated odd-offset UInt16")
        Test.assert_equal(-112_i16, pk.temp_c, "Crystal read mutated odd-offset Int16")
        Test.assert_equal(30, (pk.voltage * 10.0_f32).round.to_i, "Crystal read mutated odd-offset Float32")

        # 3. Union overlapping memory punning
        pw = LibLayoutPs2::PunWord.new
        pw.f = -2.0_f32 # IEEE-754: 0xC0000000
        Test.assert_equal(0xC000_0000_u32, pw.u, "union Float32 -> UInt32 punning")
        Test.assert_equal(0xC0_u8, pw.b[3], "union little-endian MSB byte")

        # 4. Nested structs + inline T[N] arrays + Pointer(CStruct) array indexing
        env = uninitialized LibLayoutPs2::EnvelopeFrame
        LibLayoutPs2.fill_envelope(pointerof(env))
        Test.assert_equal(0xA5_u8, env.hdr.magic, "nested packed hdr.magic")
        Test.assert_equal(513_u16, env.hdr.seq, "nested packed hdr.seq")
        Test.assert_equal("SPU2-RING", String.new(env.label), "String.new(UInt8[10]) NUL-terminated")
        Test.assert_equal(100, env.samples[0] + env.samples[1] + env.samples[2] + env.samples[3], "inline Int32[4] sum")
        Test.assert_equal(43, env.anchors[0].x + env.anchors[0].y + env.anchors[1].x + env.anchors[1].y, "inline SmallPair[2] sum")

        # 5. By-value small & large (>16B sret) structs
        sp = LibLayoutPs2::SmallPair.new
        sp.x = 12
        sp.y = -5
        sp2 = LibLayoutPs2.add_small_pair(sp, 8, 25)
        Test.assert_equal(20, sp2.x, "by-value 8B struct return .x")
        Test.assert_equal(20, sp2.y, "by-value 8B struct return .y")

        bb = LibLayoutPs2::BigBox.new
        bb.a = 1; bb.b = 2; bb.c = 3; bb.d = 4; bb.e = 5; bb.f = 6
        bb2 = LibLayoutPs2.scale_big_box(bb, 10)
        Test.assert_equal(210, bb2.a + bb2.b + bb2.c + bb2.d + bb2.e + bb2.f, "by-value 24B sret struct pass & return")

        Test.close
      CR

      tc = Citrine::Spec::Ps2TestCase.new("c_struct_layout_ps2")
      tc.target(main_cr)
      tc.boot_screen = false
      tc.enable_r2_elf_audit

      res = tc.run_and_verify(timeout: 8.seconds)
      res.should_verify_memory_map
      res.should_not_have_memory_faults
    ensure
      FileUtils.rm_rf(tmp_dir) if Dir.exists?(tmp_dir)
    end
  end
end
