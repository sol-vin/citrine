# ==============================================================================
# Basic 08 — String Literal
# Crystal 1.22 Book: Syntax and Semantics -> Literals -> String
# ==============================================================================
# Crystal strings are immutable UTF-8 byte sequences supporting `"#{...}"`
# expression interpolation, escape sequences, `%q(...)` non-interpolated raw
# strings, and multi-line `<<-IDENTIFIER` heredocs.
#
# Note on Book `Command` Literals (`` `...` ``): Standard Crystal also defines
# backtick POSIX subshell literals, which spawn `/bin/sh` on desktop OSes and
# do not apply on bare-metal PlayStation 2 without a host OS shell.

DISC_REGION_CODE = "SLUS-20900"
DISC_LAYER_COUNT = 1

# === FEATURE: Double-Quoted Interpolation, `%q(...)`, and Heredoc Literals ===
boot_uri = "cdrom0:\\#{DISC_REGION_CODE};#{DISC_LAYER_COUNT}"
raw_literal = %q(Raw %q string preserves #{interpolation} and \slashes verbatim)
system_cnf = <<-CNF
BOOT2 = #{boot_uri}
VER = 1.00
VMODE = NTSC
CNF

puts "[08_string_literal] Interpolated URI: #{boot_uri} (bytesize=#{boot_uri.bytesize})"
puts "[08_string_literal] Raw %q literal: #{raw_literal}"
puts "[08_string_literal] Heredoc SYSTEM.CNF:\n#{system_cnf}"
