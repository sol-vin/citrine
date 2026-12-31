# ==============================================================================
# Basic 59 — Tagging Methods & Recovering Stacked Annotations (`annotations`)
# Crystal 1.22 Book: Syntax and Semantics -> Annotations -> Method Annotations
# ==============================================================================
# Methods can carry both primary (`m.annotation(...)`) and stacked repeatable
# annotations (`m.annotations(...)`), inspected once all defs finish via
# `macro finished`.

STATUS_OK_CODE     = 200
FLUSHED_VRAM_PAGES =  64
UNKNOWN_CMD_CODE   =  -1

annotation DevCommand
end

annotation CmdAlias
end

# === FEATURE: Recovering `@[DevCommand]` & Stacked `@[CmdAlias]` on Methods ===
class DebugMonitor
  @[DevCommand("status")]
  @[CmdAlias("st")]
  @[CmdAlias("ping")]
  def cmd_status : Int32
    STATUS_OK_CODE
  end

  @[DevCommand("vram_flush")]
  @[CmdAlias("vf")]
  def cmd_flush : Int32
    FLUSHED_VRAM_PAGES
  end

  macro finished
    def invoke_command(trigger : String) : Int32
      case trigger
      {% for m in @type.methods %}
        {% if cmd = m.annotation(DevCommand) %}
          when {{ cmd[0] }}
            {{ m.name.id }}
          {% for al in m.annotations(CmdAlias) %}
            when {{ al[0] }}
              {{ m.name.id }}
          {% end %}
        {% end %}
      {% end %}
      else
        UNKNOWN_CMD_CODE
      end
    end
  end
end

mon = DebugMonitor.new
puts "[59_annotated_methods_recovery] 'ping' alias -> #{mon.invoke_command("ping")}"
puts "[59_annotated_methods_recovery] 'vf' alias   -> #{mon.invoke_command("vf")}"
