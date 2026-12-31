# ==============================================================================
# Basic 67 — Compile-Time Flags (`flag?`)
# Crystal 1.22 Book: Syntax and Semantics -> Compile-time flags
# ==============================================================================
# `{% if flag?(:name) %}` selects architecture- and build-mode-specific code at
# compile time so inactive branches emit zero instructions in the final binary.

# === FEATURE: Conditional Compilation via `{% if flag?(...) %}` ===
target_arch = {% if flag?(:ps2) && flag?(:r5900) && flag?(:bits32) %}
                "PS2_MIPS_R5900_32BIT_LE"
              {% else %}
                "HOST_FALLBACK"
              {% end %}

build_profile = {% if flag?(:release) %}
                  "RELEASE_OPTIMIZED"
                {% else %}
                  "DEBUG_SYMBOLS"
                {% end %}

puts "[67_compile_time_flags] Active target flag branch: #{target_arch}"
puts "[67_compile_time_flags] Active build flag branch: #{build_profile}"
