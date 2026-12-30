# ==============================================================================
# Basic 47 — Enums and `@[Flags]` Bitmasks
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Enum
# ==============================================================================
# An `enum` binds named symbolic members to integer values and automatically
# generates `.value` and predicate `?` methods. Adding `@[Flags]` assigns power-
# of-two bit values combinable with bitwise `|`.

# === FEATURE: Standard `enum`, Auto-Predicates (`?`), and `@[Flags]` Bitmasks ===
enum MediaKind
  CdRom
  DvdRom
end

@[Flags]
enum RenderPassMask
  Opaque
  Translucent
  HudOverlay
end

disc_type = MediaKind::DvdRom
active_passes = RenderPassMask::Opaque | RenderPassMask::HudOverlay

puts "[47_enums_and_flags] MediaKind: #{disc_type} (value=#{disc_type.value}, dvd_rom?=#{disc_type.dvd_rom?})"
puts "[47_enums_and_flags] Combined flags value: #{active_passes.value}"
puts "[47_enums_and_flags] includes?(Opaque): #{active_passes.includes?(RenderPassMask::Opaque)}"
puts "[47_enums_and_flags] includes?(Translucent): #{active_passes.includes?(RenderPassMask::Translucent)}"
