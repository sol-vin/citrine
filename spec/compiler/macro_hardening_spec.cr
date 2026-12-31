require "../spec_helper"
require "../../src/citrine/spec/ps2_spec"

describe "Citrine MacroExpander & Operator Overloading Hardening" do
  it "reflects @type.instance_vars defaults, types, and annotations including false vs nil named args" do
    src = <<-'CR'
      annotation FieldMeta
      end

      @[FieldMeta(version: 2)]
      struct PacketHeader
        @[FieldMeta(0, enabled: false, tag: "magic")]
        property magic : Int32 = 0x4350

        @[FieldMeta(1, enabled: true)]
        property length : Int32 = 64

        property scratch : Int32

        def initialize(@scratch : Int32 = 7)
        end

        macro emit_meta!
          def type_version : Int32
            {% if tann = @type.annotation(FieldMeta) %}
              {{ tann[:version] || 0 }}
            {% else %}
              0
            {% end %}
          end

          def summary : String
            {% items = [] of String %}
            {% for iv in @type.instance_vars %}
              {% if ann = iv.annotation(FieldMeta) %}
                {% en = ann[:enabled] %}
                {% tg = ann[:tag] || "none" %}
                {% items << "#{iv.name}[#{ann[0]}]:def=#{iv.has_default_value?}:en=#{en}:tag=#{tg}" %}
              {% end %}
            {% end %}
            {{ items.join("|") }}
          end
        end

        emit_meta!
      end

      hdr = PacketHeader.new
      puts "VER=#{hdr.type_version} SUM=#{hdr.summary}"
    CR

    tc = Citrine::Spec::Ps2TestCase.new("macro_hardening_ivar_ann")
    tc.source(src)
    tc.boot_screen = false
    cbc, _ = tc.compile
    cbc.size.should be > 32

    if Citrine::Debugger::Pcsx2Bridge.available?
      res = tc.boot_pcsx2(timeout: 3.0.seconds)
      res.should_boot_cleanly
      res.should_have_output("VER=2 SUM=magic[0]:def=true:en=false:tag=magic|length[1]:def=true:en=true:tag=none")
    end
  end

  it "reflects @type.methods visibility (public/private/protected), args, stacked annotations, and macro finished" do
    src = <<-'CR'
      annotation Route
      end
      annotation Middleware
      end

      class RouterService
        @[Route("/health")]
        @[Middleware("auth")]
        @[Middleware("ratelimit")]
        def check_health(code : Int32 = 200) : Int32
          secret_offset + code
        end

        protected def internal_hook(x : Int32) : Int32
          x
        end

        private def secret_offset : Int32
          11
        end

        macro finished
          def route_manifest : String
            {% entries = [] of String %}
            {% for m in @type.methods %}
              {% if r = m.annotation(Route) %}
                {% mws = m.annotations(Middleware).map { |mw| mw[0] }.join("+") %}
                {% entries << "#{r[0]}=>#{m.name}(#{m.args.size})[#{mws}]" %}
              {% end %}
            {% end %}
            {{ entries.join(";") }}
          end

          def visibility_counts : String
            {% pub_c = @type.methods.select { |m| m.visibility == :public }.size %}
            {% prot_c = @type.methods.select { |m| m.visibility == :protected }.size %}
            {% priv_c = @type.methods.select { |m| m.visibility == :private }.size %}
            {{ "pub=#{pub_c},prot=#{prot_c},priv=#{priv_c}" }}
          end
        end
      end

      svc = RouterService.new
      puts "ROUTES=#{svc.route_manifest} VIS=#{svc.visibility_counts} CALL=#{svc.check_health}"
    CR

    tc = Citrine::Spec::Ps2TestCase.new("macro_hardening_methods_finished")
    tc.source(src)
    tc.boot_screen = false
    cbc, _ = tc.compile
    cbc.size.should be > 32

    if Citrine::Debugger::Pcsx2Bridge.available?
      res = tc.boot_pcsx2(timeout: 3.0.seconds)
      res.should_boot_cleanly
      res.should_have_output("ROUTES=/health=>check_health(1)[auth+ratelimit] VIS=pub=1,prot=1,priv=1 CALL=211")
    end
  end

  it "peels single-statement and multi-statement nested &block DSLs, {{ yield }}, and verbatim blocks" do
    src = <<-'CR'
      macro with_banner(tag, &block)
        BANNERS << {{ tag }}
        {{ yield }}
      end

      macro emit_deferred_helper
        {% verbatim do %}
          macro double_lit(v)
            ({{ v }}) * 2
          end
        {% end %}
      end

      emit_deferred_helper

      BANNERS = [] of String
      acc = 0
      with_banner("BOOT") do
        acc += double_lit(21)
      end

      puts "BANNERS=#{BANNERS.join(",")} ACC=#{acc}"
    CR

    tc = Citrine::Spec::Ps2TestCase.new("macro_hardening_yield_verbatim")
    tc.source(src)
    tc.boot_screen = false
    cbc, _ = tc.compile
    cbc.size.should be > 32

    if Citrine::Debugger::Pcsx2Bridge.available?
      res = tc.boot_pcsx2(timeout: 3.0.seconds)
      res.should_boot_cleanly
      res.should_have_output("BANNERS=BOOT ACC=42")
    end
  end

  it "dispatches custom unary (~, -, +) and overloaded infix (<<, >>) operators without breaking primitive bitwise ops" do
    src = <<-'CR'
      class ByteStreamBuilder
        getter checksum : Int32
        getter count : Int32

        def initialize(@checksum : Int32 = 0, @count : Int32 = 0)
        end

        def <<(word : Int32) : ByteStreamBuilder
          @checksum = (@checksum + word) & 0xFFFF
          @count += 1
          self
        end

        def <<(tag : String) : ByteStreamBuilder
          @checksum = (@checksum + tag.bytesize * 100) & 0xFFFF
          @count += 1
          self
        end

        def >>(shift : Int32) : Int32
          @checksum >> shift
        end

        def ~ : Int32
          @checksum ^ 0xFF
        end

        def - : Int32
          -@checksum
        end
      end

      b = ByteStreamBuilder.new
      b << 25 << "PS2"
      prim_tilde = (~0x0F) & 0xFF
      puts "CNT=#{b.count} SUM=#{b.checksum} SHR=#{b >> 1} INV=#{~b} NEG=#{-b} PRIM=#{prim_tilde}"
    CR

    tc = Citrine::Spec::Ps2TestCase.new("macro_hardening_custom_unary_and_shift_ops")
    tc.source(src)
    tc.boot_screen = false
    cbc, _ = tc.compile
    cbc.size.should be > 32

    if Citrine::Debugger::Pcsx2Bridge.available?
      res = tc.boot_pcsx2(timeout: 3.0.seconds)
      res.should_boot_cleanly
      res.should_have_output("CNT=2 SUM=325 SHR=162 INV=442 NEG=-325 PRIM=240")
    end
  end
end
