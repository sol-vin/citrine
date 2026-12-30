# ==============================================================================
# Basic 32 — Type Inference and Union Types
# Crystal 1.22 Book: Syntax and Semantics -> Types and Methods -> Union Types
# ==============================================================================
# When an expression can evaluate to values of more than one type across branches,
# Crystal automatically forms a compile-time Union Type (`Int32 | String`) and
# verifies that any method called on the union exists on all member types.

USE_NUMERIC_PORT = false
FALLBACK_PORT_ID = 2048
NAMED_PORT_ALIAS = "pine_ipc_socket"

# === FEATURE: Inferred Compile-Time Union Type (`Int32 | String`) ===
endpoint = if USE_NUMERIC_PORT
             FALLBACK_PORT_ID
           else
             NAMED_PORT_ALIAS
           end

# `.to_s` is valid on both `Int32` and `String`, so calling it on the union is type-safe.
puts "[32_union_types] Union value as string: #{endpoint.to_s}"
