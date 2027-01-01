---
title: PS2 Draw3D CCW mesh winding, Float32 parameter typing, and BoundingBox min/max inference
---

## Decided
- Use explicit `: Float32` parameter restrictions (never abstract `: Number`) on PS2 runtime methods such as `Mesh#scale_uvs!` and `Mesh#translate!`, and emit direct scalar vertices in `Mesh.gen_*` with outward CCW winding so `CullMode::Back` renders all 7 procedural primitives cleanly.
- Guard `Enumerable#min`/`#max` and `type_inference.cr` against `BoundingBox` receivers so `bounds.min` and `bounds.max` resolve to `BoundingBox` methods returning `Vector3`.

## Tried and ruled out
- Calling `.to_f32` on a `: Number`-typed parameter when passed negated `Float32` variables (`-cx`): the Citrine PS2 bytecode compiler lowers `.to_f32` on untyped `: Number` parameters as integer-to-float `cvt.s.w` on the IEEE-754 float bit pattern.
- Polling `Citrine::Input.pad(0).just_pressed?` without calling `Citrine::Input.update` each frame: prefer direct hardware `Citrine.button_pressed?(port, Button::...)`, `Citrine.button_down?`, and `Citrine.get_analog`.

## Watch out
- Top-level constant `Array` literals in PS2 scripts are initialized in `__main__` local scope rather than global slots accessible inside `def` helpers; pass arrays explicitly or use zero-allocation `case / when` helpers for lookup strings.
