# ==============================================================================
# Basic 27 — Cooperative Fiber Swapping (`spawn` & `Fiber.yield`)
# Crystal 1.22 Book: Concurrency Foundation -> Fibers & Cooperative Context Switching
# ==============================================================================
# Crystal fibers are lightweight cooperative coroutines scheduled in user space.
# Calling `spawn` queues a new fiber, and `Fiber.yield` explicitly swaps control
# to waiting fibers and resumes right where it left off on the next yield.

STEP_ALPHA = 1
STEP_BETA  = 2

# === FEATURE: Spawning Fibers & Explicit `Fiber.yield` Context Swapping ===
timeline = [] of String

spawn do
  timeline << "worker_A:step_#{STEP_ALPHA}"
  Fiber.yield # Pause worker_A and swap to the next runnable fiber
  timeline << "worker_A:step_#{STEP_BETA}"
end

spawn do
  timeline << "worker_B:step_#{STEP_ALPHA}"
  Fiber.yield # Pause worker_B and swap back out
  timeline << "worker_B:step_#{STEP_BETA}"
end

timeline << "main:before_yield_1"
Fiber.yield # Runs both spawned fibers up to their first `Fiber.yield`
timeline << "main:between_yields"
Fiber.yield # Resumes both spawned fibers to completion
timeline << "main:finished"

puts "[27_fiber_swapping] Interleaved execution order:"
puts "[27_fiber_swapping] #{timeline.join(" -> ")}"
