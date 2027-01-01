# ==============================================================================
# Basic 76 — `macro method_missing` & `included` / `extended` / `inherited` Hooks
# Section 10: Generics, Advanced Idioms & DSLs (Console-Only)
# ==============================================================================
# `macro method_missing(call)` synthesizes strongly-typed code on demand for
# undefined method calls, while `included`, `extended`, and `inherited` hooks
# automatically instrument types at compile time.

module AuditableMixin
  macro included
    def mixin_origin : String
      "included_into:{{@type.name}}"
    end
  end

  macro extended
    def self.extension_origin : String
      "extended_onto:{{@type.name}}"
    end
  end
end

abstract class HardwareDriver
  @@registered = [] of String

  def self.registered_drivers : Array(String)
    @@registered
  end

  macro inherited
    def driver_id : String
      "DRV::{{@type.name.upcase}}"
    end
  end
end

class OhciUsbDriver < HardwareDriver
  include AuditableMixin
  extend AuditableMixin
end

class DynamicConfigBag
  def initialize
    @store = {} of String => String
  end

  macro method_missing(call)
    {% mname = call.name.stringify %}
    {% if mname.ends_with?("=") %}
      @store[{{mname[0...-1]}}] = ({{call.args[0]}}).to_s
    {% elsif mname.ends_with?("?") %}
      @store.has_key?({{mname[0...-1]}})
    {% else %}
      @store[{{mname}}]? || "unset"
    {% end %}
  end
end

module RpcCommandBus
  extend self

  macro method_missing(call)
    "RPC::{{call.name.id.upcase}}(argc={{call.args.size}})"
  end
end

drv = OhciUsbDriver.new
bag = DynamicConfigBag.new
bag.video_mode = "NTSC_640x448"
bag.frame_budget_ms = 16

rpc_ping = RpcCommandBus.sync_clock(1, 2, 3)

puts "[76_method_missing_and_module_hooks] driver=#{drv.driver_id} inc=#{drv.mixin_origin} ext=#{OhciUsbDriver.extension_origin}"
puts "[76_method_missing_and_module_hooks] bag_mode=#{bag.video_mode} bag_budget=#{bag.frame_budget_ms} has_mode=#{bag.video_mode?} missing=#{bag.audio_bus}"
puts "[76_method_missing_and_module_hooks] module_mm=#{rpc_ping}"
