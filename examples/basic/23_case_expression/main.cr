# ==============================================================================
# Basic 23 — `case` Expression
# Crystal 1.22 Book: Syntax and Semantics -> Control Expressions -> case
# ==============================================================================
# `case` / `when` dispatches against exact values, intervals (`Range`), or types
# using `===` case-equality semantics and returns the matched branch's value.

HTTP_OK_MIN        = 200
HTTP_OK_MAX        = 299
HTTP_NOT_FOUND     = 404
SAMPLE_STATUS_CODE = 204

# === FEATURE: `case` / `when` Value and Range Pattern Matching ===
status_category = case SAMPLE_STATUS_CODE
                  when HTTP_OK_MIN..HTTP_OK_MAX
                    "SUCCESS_2XX"
                  when HTTP_NOT_FOUND
                    "MISSING_RESOURCE"
                  else
                    "OTHER_STATUS"
                  end

puts "[23_case_expression] Input code: #{SAMPLE_STATUS_CODE}"
puts "[23_case_expression] Matched category: #{status_category}"
