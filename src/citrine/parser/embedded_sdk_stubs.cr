module Citrine
  # Compile-time embedded Citrine SDK module stubs (`src/stubs/citrine/**/*.cr`).
  # Guarantees `require "citrine/overlay"`, `require "citrine/collision3d"`,
  # `require "citrine/fps"`, etc. resolve identically inside WebAssembly
  # (`citrine_studio.wasm`) and standalone `citrine` binaries shipped outside
  # the SDK source tree.
  module EmbeddedSdkStubs
    {% begin %}
      {% stub_names = [
           "citrine/assets",
           "citrine/audio",
           "citrine/billboard3d",
           "citrine/camera",
           "citrine/clock",
           "citrine/collections",
           "citrine/collision3d",
           "citrine/compute",
           "citrine/context",
           "citrine/draw",
           "citrine/draw2d",
           "citrine/draw3d",
           "citrine/events",
           "citrine/fastmath",
           "citrine/fps",
           "citrine/fs",
           "citrine/gl",
           "citrine/inputmap",
           "citrine/io",
           "citrine/lighting",
           "citrine/math",
           "citrine/net",
           "citrine/overlay",
           "citrine/particles3d",
           "citrine/physics",
           "citrine/raytracer",
           "citrine/regex",
           "citrine/rng",
           "citrine/scene",
           "citrine/shader",
           "citrine/string",
           "citrine/system",
           "citrine/time",
           "citrine/ui",
           "citrine/video",
           "citrine/concurrency/future",
           "citrine/concurrency/mutex",
           "citrine/concurrency/once",
           "citrine/concurrency/pipeline",
           "citrine/concurrency/safety",
           "citrine/concurrency/scope",
           "citrine/concurrency/select",
           "citrine/concurrency/semaphore",
           "citrine/concurrency/wait_group",
           "citrine/concurrency/worker_pool",
           "citrine/hardware/cdvd",
           "citrine/hardware/dma",
           "citrine/hardware/dmac",
           "citrine/hardware/eyetoy",
           "citrine/hardware/firewire",
           "citrine/hardware/gif",
           "citrine/hardware/gs",
           "citrine/hardware/hdd",
           "citrine/hardware/iop",
           "citrine/hardware/memcard",
           "citrine/hardware/virtual_pad",
           "citrine/hardware/vu0",
           "citrine/input/usb",
           "citrine/physics/box2d",
           "citrine/physics/collision",
           "citrine/physics/verlet",
           "citrine/rng/secure",
         ] %}

      def self.source_for(req_name : String) : String?
        clean = req_name.gsub('\\', '/').sub(/\.cr\z/, "")
        case clean
        {% for name in stub_names %}
        when {{ name }}
          {{ read_file("#{__DIR__}/../../stubs/#{name.id}.cr") }}
        {% end %}
        else
          nil
        end
      end
    {% end %}
  end
end
