require "./opcode"
require "./bytecode_compiler/types"

module Citrine
  class BytecodeOptimizer
    getter opt_level : Int32
    getter constants : Array(ConstValue)

    def initialize(@constants : Array(ConstValue), @opt_level : Int32 = 1)
    end

    def optimize(instructions : Array(Instruction)) : Array(Instruction)
      return instructions if @opt_level <= 0 || instructions.empty?

      insts = instructions.dup

      # Pass 1: Safe 32-bit Constant Folding & Algebraic Simplification
      insts = run_constant_folding(insts)

      # Pass 2: Basic-Block Copy Propagation
      insts = run_copy_propagation(insts)

      # Pass 3: Citrine-32 Peephole Instruction Fusion (Compare-Branch, Loop-Dec-Branch, MADD)
      insts = run_peephole_fusion(insts)

      # Pass 4: Dead Code Elimination (unreachable instructions after Return/Jump)
      insts = run_dead_code_elimination(insts)

      # Pass 5: NOP Compaction & Jump Offset Fixup
      insts = run_nop_compaction(insts)

      insts
    end

    # Emits the most compact exact representation for a folded 32-bit signed/unsigned integer:
    # Zero, MinusOne, Int16 (-32768..32767), UInt16 (32768..65535), or a Constant-Pool LoadConst.
    private def emit_folded_int32(dst : UInt8, val : Int32) : Instruction
      if val == 0
        Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Zero.value, dst, 0_u16)
      elsif val == -1
        Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::MinusOne.value, dst, 0xFFFF_u16)
      elsif val >= -32768 && val <= 32767
        Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Int16.value, dst, (val & 0xFFFF).to_u16)
      elsif val > 32767 && val <= 65535
        Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::UInt16.value, dst, val.to_u16)
      else
        cv = ConstValue.new(ConstType::Int32, int_val: val, uint_val: val.to_u32!)
        c_idx = @constants.index(cv)
        unless c_idx
          @constants << cv
          c_idx = @constants.size - 1
        end
        Instruction.encode_ab_imm(Opcode::LoadConst, dst, c_idx.to_u16)
      end
    end

    private def record_move_or_clear(known_ints : Hash(UInt8, Int32), dst : UInt8, src : UInt8)
      if known_ints.has_key?(src)
        known_ints[dst] = known_ints[src]
      else
        known_ints.delete(dst)
      end
    end

    private def run_constant_folding(instructions : Array(Instruction)) : Array(Instruction)
      result = instructions.dup
      jump_targets = collect_jump_targets(instructions)
      known_ints = Hash(UInt8, Int32).new

      result.each_with_index do |inst, idx|
        if jump_targets.includes?(idx)
          known_ints.clear
        end

        case inst.opcode
        when Opcode::LoadImm
          case inst.subop
          when LoadImmSubOp::Int16.value
            raw_val = inst.imm16.to_i32
            known_ints[inst.dst] = raw_val >= 0x8000 ? raw_val - 0x10000 : raw_val
          when LoadImmSubOp::UInt16.value
            known_ints[inst.dst] = inst.imm16.to_i32
          when LoadImmSubOp::Zero.value, LoadImmSubOp::Nil.value
            known_ints[inst.dst] = 0
          when LoadImmSubOp::MinusOne.value
            known_ints[inst.dst] = -1
          when LoadImmSubOp::Bool.value
            known_ints[inst.dst] = inst.imm16 != 0 ? 1 : 0
          when LoadImmSubOp::Upper16.value
            known_ints[inst.dst] = (inst.imm16.to_u32 << 16).to_i32!
          else
            known_ints.delete(inst.dst)
          end
        when Opcode::LoadConst
          c_idx = inst.imm16.to_i32
          if c_idx >= 0 && c_idx < @constants.size
            cv = @constants[c_idx]
            if cv.type == ConstType::Int32
              known_ints[inst.dst] = cv.int_val
            elsif cv.type == ConstType::Color
              known_ints[inst.dst] = cv.uint_val.to_i32!
            else
              known_ints.delete(inst.dst)
            end
          else
            known_ints.delete(inst.dst)
          end
        when Opcode::Move
          if inst.subop == MoveSubOp::Move32.value && inst.dst == inst.a
            result[idx] = Instruction.encode_rrr(Opcode::Sys, SysSubOp::Nop.value, 0_u8, 0_u8, 0_u8)
          elsif inst.subop == MoveSubOp::Move32.value
            record_move_or_clear(known_ints, inst.dst, inst.a)
          else
            known_ints.delete(inst.dst)
            known_ints.delete(inst.a) if inst.subop == MoveSubOp::Swap.value
          end
        when Opcode::Add
          dst = inst.dst
          a = inst.a
          b = inst.b
          if inst.subop > AddSubOp::AdduI32.value
            known_ints.delete(dst)
          elsif known_ints.has_key?(a) && known_ints.has_key?(b)
            sum = known_ints[a] &+ known_ints[b]
            result[idx] = emit_folded_int32(dst, sum)
            known_ints[dst] = sum
          elsif known_ints.has_key?(b) && known_ints[b] == 0
            result[idx] = Instruction.encode_rrr(Opcode::Move, MoveSubOp::Move32.value, dst, a, 0_u8)
            record_move_or_clear(known_ints, dst, a)
          elsif known_ints.has_key?(a) && known_ints[a] == 0
            result[idx] = Instruction.encode_rrr(Opcode::Move, MoveSubOp::Move32.value, dst, b, 0_u8)
            record_move_or_clear(known_ints, dst, b)
          else
            known_ints.delete(dst)
          end
        when Opcode::Sub
          dst = inst.dst
          a = inst.a
          b = inst.b
          if inst.subop == SubSubOp::NegI32.value
            if known_ints.has_key?(a)
              neg_v = 0 &- known_ints[a]
              result[idx] = emit_folded_int32(dst, neg_v)
              known_ints[dst] = neg_v
            else
              known_ints.delete(dst)
            end
          elsif inst.subop > SubSubOp::SubuI32.value
            known_ints.delete(dst)
          elsif known_ints.has_key?(a) && known_ints.has_key?(b)
            diff = known_ints[a] &- known_ints[b]
            result[idx] = emit_folded_int32(dst, diff)
            known_ints[dst] = diff
          elsif known_ints.has_key?(b) && known_ints[b] == 0
            result[idx] = Instruction.encode_rrr(Opcode::Move, MoveSubOp::Move32.value, dst, a, 0_u8)
            record_move_or_clear(known_ints, dst, a)
          else
            known_ints.delete(dst)
          end
        when Opcode::Mul
          dst = inst.dst
          a = inst.a
          b = inst.b
          if inst.subop != MulSubOp::MulLo.value
            known_ints.delete(dst)
          elsif known_ints.has_key?(a) && known_ints.has_key?(b)
            prod = known_ints[a] &* known_ints[b]
            result[idx] = emit_folded_int32(dst, prod)
            known_ints[dst] = prod
          elsif known_ints.has_key?(b) && known_ints[b] == 1
            result[idx] = Instruction.encode_rrr(Opcode::Move, MoveSubOp::Move32.value, dst, a, 0_u8)
            record_move_or_clear(known_ints, dst, a)
          elsif known_ints.has_key?(a) && known_ints[a] == 1
            result[idx] = Instruction.encode_rrr(Opcode::Move, MoveSubOp::Move32.value, dst, b, 0_u8)
            record_move_or_clear(known_ints, dst, b)
          elsif (known_ints.has_key?(b) && known_ints[b] == 0) || (known_ints.has_key?(a) && known_ints[a] == 0)
            result[idx] = Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Zero.value, dst, 0_u16)
            known_ints[dst] = 0
          else
            known_ints.delete(dst)
          end
        when Opcode::Bitwise
          dst = inst.dst
          a = inst.a
          b = inst.b
          case inst.subop
          when BitwiseSubOp::And.value
            if known_ints.has_key?(a) && known_ints.has_key?(b)
              val = known_ints[a] & known_ints[b]
              result[idx] = emit_folded_int32(dst, val)
              known_ints[dst] = val
            elsif (known_ints.has_key?(b) && known_ints[b] == 0) || (known_ints.has_key?(a) && known_ints[a] == 0)
              result[idx] = Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Zero.value, dst, 0_u16)
              known_ints[dst] = 0
            elsif known_ints.has_key?(b) && known_ints[b] == -1
              result[idx] = Instruction.encode_rrr(Opcode::Move, MoveSubOp::Move32.value, dst, a, 0_u8)
              record_move_or_clear(known_ints, dst, a)
            elsif known_ints.has_key?(a) && known_ints[a] == -1
              result[idx] = Instruction.encode_rrr(Opcode::Move, MoveSubOp::Move32.value, dst, b, 0_u8)
              record_move_or_clear(known_ints, dst, b)
            else
              known_ints.delete(dst)
            end
          when BitwiseSubOp::Or.value
            if known_ints.has_key?(a) && known_ints.has_key?(b)
              val = known_ints[a] | known_ints[b]
              result[idx] = emit_folded_int32(dst, val)
              known_ints[dst] = val
            elsif known_ints.has_key?(b) && known_ints[b] == 0
              result[idx] = Instruction.encode_rrr(Opcode::Move, MoveSubOp::Move32.value, dst, a, 0_u8)
              record_move_or_clear(known_ints, dst, a)
            elsif known_ints.has_key?(a) && known_ints[a] == 0
              result[idx] = Instruction.encode_rrr(Opcode::Move, MoveSubOp::Move32.value, dst, b, 0_u8)
              record_move_or_clear(known_ints, dst, b)
            else
              known_ints.delete(dst)
            end
          when BitwiseSubOp::Xor.value
            if known_ints.has_key?(a) && known_ints.has_key?(b)
              val = known_ints[a] ^ known_ints[b]
              result[idx] = emit_folded_int32(dst, val)
              known_ints[dst] = val
            elsif a == b
              result[idx] = Instruction.encode_r_imm(Opcode::LoadImm, LoadImmSubOp::Zero.value, dst, 0_u16)
              known_ints[dst] = 0
            elsif known_ints.has_key?(b) && known_ints[b] == 0
              result[idx] = Instruction.encode_rrr(Opcode::Move, MoveSubOp::Move32.value, dst, a, 0_u8)
              record_move_or_clear(known_ints, dst, a)
            elsif known_ints.has_key?(a) && known_ints[a] == 0
              result[idx] = Instruction.encode_rrr(Opcode::Move, MoveSubOp::Move32.value, dst, b, 0_u8)
              record_move_or_clear(known_ints, dst, b)
            else
              known_ints.delete(dst)
            end
          else
            known_ints.delete(dst)
          end
        when Opcode::Shift
          dst = inst.dst
          a = inst.a
          b = inst.b
          case inst.subop
          when ShiftSubOp::Sll.value
            if known_ints.has_key?(a) && known_ints.has_key?(b)
              shamt = known_ints[b] & 31
              val = ((known_ints[a].to_u32! << shamt) & 0xFFFFFFFF_u32).to_i32!
              result[idx] = emit_folded_int32(dst, val)
              known_ints[dst] = val
            elsif known_ints.has_key?(b) && known_ints[b] == 0
              result[idx] = Instruction.encode_rrr(Opcode::Move, MoveSubOp::Move32.value, dst, a, 0_u8)
              record_move_or_clear(known_ints, dst, a)
            else
              known_ints.delete(dst)
            end
          when ShiftSubOp::Srl.value
            if known_ints.has_key?(a) && known_ints.has_key?(b)
              shamt = known_ints[b] & 31
              val = (known_ints[a].to_u32! >> shamt).to_i32!
              result[idx] = emit_folded_int32(dst, val)
              known_ints[dst] = val
            elsif known_ints.has_key?(b) && known_ints[b] == 0
              result[idx] = Instruction.encode_rrr(Opcode::Move, MoveSubOp::Move32.value, dst, a, 0_u8)
              record_move_or_clear(known_ints, dst, a)
            else
              known_ints.delete(dst)
            end
          when ShiftSubOp::Sra.value
            if known_ints.has_key?(a) && known_ints.has_key?(b)
              shamt = known_ints[b] & 31
              val = known_ints[a] >> shamt
              result[idx] = emit_folded_int32(dst, val)
              known_ints[dst] = val
            elsif known_ints.has_key?(b) && known_ints[b] == 0
              result[idx] = Instruction.encode_rrr(Opcode::Move, MoveSubOp::Move32.value, dst, a, 0_u8)
              record_move_or_clear(known_ints, dst, a)
            else
              known_ints.delete(dst)
            end
          else
            known_ints.delete(dst)
          end
        when Opcode::Call, Opcode::CallNative, Opcode::FiberOp, Opcode::ChannelOp, Opcode::Ps2Hw, Opcode::InlineAsm
          known_ints.clear
        when Opcode::Jump, Opcode::BranchZ, Opcode::BranchCmp, Opcode::LoopDecBr
          known_ints.clear
        else
          known_ints.delete(inst.dst)
        end
      end

      result
    end

    # Conservative basic-block copy propagation across scalar register reads.
    # Preserves contiguous `Call` / `CallNative` / `FiberOp` argument windows intact.
    private def run_copy_propagation(instructions : Array(Instruction)) : Array(Instruction)
      result = instructions.dup
      jump_targets = collect_jump_targets(instructions)
      copies = Hash(UInt8, UInt8).new

      invalidate_reg = ->(r : UInt8) {
        copies.delete(r)
        copies.reject! { |_, src| src == r }
      }

      result.each_with_index do |inst, idx|
        if jump_targets.includes?(idx)
          copies.clear
        end

        op = inst.opcode
        subop = inst.subop
        dst = inst.dst
        a = inst.a
        b = inst.b

        case op
        when Opcode::Move
          if subop == MoveSubOp::Move32.value
            src = copies[a]? || a
            if src == dst
              result[idx] = Instruction.encode_rrr(Opcode::Sys, SysSubOp::Nop.value, 0_u8, 0_u8, 0_u8)
            else
              if src != a
                result[idx] = Instruction.encode_rrr(Opcode::Move, MoveSubOp::Move32.value, dst, src, 0_u8)
              end
              invalidate_reg.call(dst)
              copies[dst] = src
            end
          else
            invalidate_reg.call(dst)
            invalidate_reg.call(a) if subop == MoveSubOp::Swap.value
          end
        when Opcode::Add
          if subop <= AddSubOp::AddStr.value
            na = copies[a]? || a
            nb = copies[b]? || b
            result[idx] = Instruction.encode_rrr(op, subop, dst, na, nb) if na != a || nb != b
          elsif subop == AddSubOp::AddImm8.value
            na = copies[a]? || a
            result[idx] = Instruction.encode_rrr(op, subop, dst, na, b) if na != a
          end
          invalidate_reg.call(dst)
        when Opcode::Sub
          if subop <= SubSubOp::SubuI32.value
            na = copies[a]? || a
            nb = copies[b]? || b
            result[idx] = Instruction.encode_rrr(op, subop, dst, na, nb) if na != a || nb != b
          elsif subop == SubSubOp::NegI32.value || subop == SubSubOp::SubImm8.value
            na = copies[a]? || a
            result[idx] = Instruction.encode_rrr(op, subop, dst, na, b) if na != a
          end
          invalidate_reg.call(dst)
        when Opcode::Mul
          if subop <= MulSubOp::MuluHi.value
            na = copies[a]? || a
            nb = copies[b]? || b
            result[idx] = Instruction.encode_rrr(op, subop, dst, na, nb) if na != a || nb != b
          elsif subop == MulSubOp::MulImm8.value
            na = copies[a]? || a
            result[idx] = Instruction.encode_rrr(op, subop, dst, na, b) if na != a
          end
          invalidate_reg.call(dst)
        when Opcode::DivMod, Opcode::Bitwise, Opcode::Shift, Opcode::Compare
          na = copies[a]? || a
          nb = copies[b]? || b
          result[idx] = Instruction.encode_rrr(op, subop, dst, na, nb) if na != a || nb != b
          invalidate_reg.call(dst)
        when Opcode::Test
          na = copies[a]? || a
          nb = (subop == 6_u8 || subop == 7_u8) ? (copies[b]? || b) : b
          result[idx] = Instruction.encode_rrr(op, subop, dst, na, nb) if na != a || nb != b
          invalidate_reg.call(dst)
        when Opcode::FloatAlu
          na = copies[a]? || a
          nb = subop <= FloatAluSubOp::Fdiv.value ? (copies[b]? || b) : b
          result[idx] = Instruction.encode_rrr(op, subop, dst, na, nb) if na != a || nb != b
          invalidate_reg.call(dst)
        when Opcode::BranchZ
          nd = copies[dst]? || dst
          result[idx] = Instruction.encode_branch_rel(Opcode::BranchZ, subop, nd, inst.branch_offset) if nd != dst
          copies.clear
        when Opcode::BranchCmp
          nd = copies[dst]? || dst
          na = copies[a]? || a
          result[idx] = Instruction.encode_branch_cmp(subop, nd, na, inst.offset8) if nd != dst || na != a
          copies.clear
        when Opcode::Return
          if subop == ReturnSubOp::Val.value
            nd = copies[dst]? || dst
            result[idx] = Instruction.encode_r_imm(Opcode::Return, subop, nd, inst.imm16) if nd != dst
          end
          copies.clear
        when Opcode::Jump, Opcode::LoopDecBr, Opcode::Call, Opcode::CallNative, Opcode::FiberOp, Opcode::ChannelOp, Opcode::Ps2Hw, Opcode::InlineAsm
          copies.clear
        when Opcode::StoreMem
          # StoreMem leaves dst unchanged in memory (writes R[dst] to *(R[a]+R[b]))
        else
          invalidate_reg.call(dst)
        end
      end

      result
    end

    private def run_peephole_fusion(instructions : Array(Instruction)) : Array(Instruction)
      return instructions if instructions.size < 2
      result = instructions.dup
      jump_targets = collect_jump_targets(instructions)
      known_ints = Hash(UInt8, Int32).new

      i = 0
      while i < result.size - 1
        inst1 = result[i]
        inst2 = result[i + 1]

        if inst1.opcode == Opcode::LoadImm
          case inst1.subop
          when LoadImmSubOp::Int16.value
            raw_val = inst1.imm16.to_i32
            known_ints[inst1.dst] = raw_val >= 0x8000 ? raw_val - 0x10000 : raw_val
          when LoadImmSubOp::UInt16.value
            known_ints[inst1.dst] = inst1.imm16.to_i32
          when LoadImmSubOp::Zero.value, LoadImmSubOp::Nil.value
            known_ints[inst1.dst] = 0
          when LoadImmSubOp::MinusOne.value
            known_ints[inst1.dst] = -1
          end
        end

        if jump_targets.includes?(i + 1)
          i += 1
          next
        end

        # 1. Compare-and-Branch Fusion: OP_COMPARE + OP_BRANCH_Z -> OP_BRANCH_CMP
        if inst1.opcode == Opcode::Compare && inst2.opcode == Opcode::BranchZ
          cmp_dst = inst1.dst
          branch_cond = inst2.dst
          if cmp_dst == branch_cond && inst1.subop <= CompareSubOp::Ge.value && !register_read_outside_pair?(result, cmp_dst, i, i + 1)
            offset = inst2.branch_offset
            if offset >= -128 && offset <= 127
              cmp_op = inst1.subop
              fused_cmp : BranchCmpSubOp? = nil

              if inst2.subop == BranchZSubOp::Truthy.value
                fused_cmp = BranchCmpSubOp.from_value(cmp_op)
              elsif inst2.subop == BranchZSubOp::Falsy.value
                fused_cmp = case CompareSubOp.from_value(cmp_op)
                            when CompareSubOp::Eq then BranchCmpSubOp::Bne
                            when CompareSubOp::Ne then BranchCmpSubOp::Beq
                            when CompareSubOp::Lt then BranchCmpSubOp::Bge
                            when CompareSubOp::Le then BranchCmpSubOp::Bgt
                            when CompareSubOp::Gt then BranchCmpSubOp::Ble
                            when CompareSubOp::Ge then BranchCmpSubOp::Blt
                            else                       nil
                            end
              end

              if fused_cmp
                result[i] = Instruction.encode_rrr(Opcode::Sys, SysSubOp::Nop.value, 0_u8, 0_u8, 0_u8)
                result[i + 1] = Instruction.encode_branch_cmp(fused_cmp, inst1.a, inst1.b, offset.to_i8)
                i += 2
                next
              end
            end
          end
        end

        # 2. Loop Decrement & Branch Fusion: OP_SUB(reg, 1) + OP_BRANCH_Z -> OP_LOOP_DEC_BR
        if inst1.opcode == Opcode::Sub && inst1.subop != SubSubOp::NegI32.value && inst2.opcode == Opcode::BranchZ
          reg = inst1.dst
          is_dec_one = (inst1.a == reg) && ((known_ints.has_key?(inst1.b) && known_ints[inst1.b] == 1) || (inst1.subop == SubSubOp::SubImm8.value && inst1.b == 1_u8))
          if is_dec_one && inst2.dst == reg
            mode : LoopDecBrSubOp? = nil
            if inst2.subop == BranchZSubOp::Nonzero.value || inst2.subop == BranchZSubOp::Pos.value
              mode = LoopDecBrSubOp::DecBrNz
            elsif inst2.subop == BranchZSubOp::Zero.value || inst2.subop == BranchZSubOp::Neg.value
              mode = LoopDecBrSubOp::DecBrGez
            end

            if mode
              result[i] = Instruction.encode_rrr(Opcode::Sys, SysSubOp::Nop.value, 0_u8, 0_u8, 0_u8)
              result[i + 1] = Instruction.encode_loop_dec_br(mode, reg, inst2.branch_offset)
              i += 2
              next
            end
          end
        end

        # 3. Fused Multiply-Accumulate: OP_MUL + OP_ADD -> OP_FUSED_MADD
        if inst1.opcode == Opcode::Mul && inst2.opcode == Opcode::Add
          prod_reg = inst1.dst
          add_dst = inst2.dst
          if ((inst2.a == prod_reg && inst2.b == add_dst) || (inst2.b == prod_reg && inst2.a == add_dst)) &&
             (prod_reg == add_dst || !register_read_outside_pair?(result, prod_reg, i, i + 1))
            result[i] = Instruction.encode_rrr(Opcode::Sys, SysSubOp::Nop.value, 0_u8, 0_u8, 0_u8)
            result[i + 1] = Instruction.encode_fused_madd(FusedMaddSubOp::MaddI32, add_dst, inst1.a, inst1.b)
            i += 2
            next
          end
        end

        # 4. Fused Multiply-Subtract: OP_MUL + OP_SUB -> OP_FUSED_MADD (MsubI32)
        if inst1.opcode == Opcode::Mul && inst2.opcode == Opcode::Sub
          prod_reg = inst1.dst
          sub_dst = inst2.dst
          if inst2.a == sub_dst && inst2.b == prod_reg &&
             (prod_reg == sub_dst || !register_read_outside_pair?(result, prod_reg, i, i + 1))
            result[i] = Instruction.encode_rrr(Opcode::Sys, SysSubOp::Nop.value, 0_u8, 0_u8, 0_u8)
            result[i + 1] = Instruction.encode_fused_madd(FusedMaddSubOp::MsubI32, sub_dst, inst1.a, inst1.b)
            i += 2
            next
          end
        end

        # 5. Fused Float MADD & MSUB: OP_FLOAT_ALU(Mul) + OP_FLOAT_ALU(Add/Sub) -> OP_FUSED_MADD
        if inst1.opcode == Opcode::FloatAlu && inst1.subop == FloatAluSubOp::Fmul.value && inst2.opcode == Opcode::FloatAlu
          prod_reg = inst1.dst
          float_dst = inst2.dst
          if inst2.subop == FloatAluSubOp::Fadd.value && ((inst2.a == prod_reg && inst2.b == float_dst) || (inst2.b == prod_reg && inst2.a == float_dst)) &&
             (prod_reg == float_dst || !register_read_outside_pair?(result, prod_reg, i, i + 1))
            result[i] = Instruction.encode_rrr(Opcode::Sys, SysSubOp::Nop.value, 0_u8, 0_u8, 0_u8)
            result[i + 1] = Instruction.encode_fused_madd(FusedMaddSubOp::MaddF32, float_dst, inst1.a, inst1.b)
            i += 2
            next
          elsif inst2.subop == FloatAluSubOp::Fsub.value && (inst2.a == float_dst && inst2.b == prod_reg) &&
                (prod_reg == float_dst || !register_read_outside_pair?(result, prod_reg, i, i + 1))
            result[i] = Instruction.encode_rrr(Opcode::Sys, SysSubOp::Nop.value, 0_u8, 0_u8, 0_u8)
            result[i + 1] = Instruction.encode_fused_madd(FusedMaddSubOp::MsubF32, float_dst, inst1.a, inst1.b)
            i += 2
            next
          end
        end

        # 6. Fused Vector2 Dot Product: OP_VEC2_MATH(Mul) + OP_FLOAT_ALU(Add)/OP_ADD -> OP_FUSED_MADD (DotProductVec2)
        if inst1.opcode == Opcode::Vec2Math && inst1.subop == Vec2MathSubOp::Mul.value
          prod_reg = inst1.dst
          if inst2.opcode == Opcode::FloatAlu && inst2.subop == FloatAluSubOp::Fadd.value
            dot_dst = inst2.dst
            if ((inst2.a == prod_reg && inst2.b == dot_dst) || (inst2.b == prod_reg && inst2.a == dot_dst)) &&
               (prod_reg == dot_dst || !register_read_outside_pair?(result, prod_reg, i, i + 1))
              result[i] = Instruction.encode_rrr(Opcode::Sys, SysSubOp::Nop.value, 0_u8, 0_u8, 0_u8)
              result[i + 1] = Instruction.encode_fused_madd(FusedMaddSubOp::DotProductVec2, dot_dst, inst1.a, inst1.b)
              i += 2
              next
            end
          elsif inst2.opcode == Opcode::Add
            dot_dst = inst2.dst
            if ((inst2.a == prod_reg && inst2.b == dot_dst) || (inst2.b == prod_reg && inst2.a == dot_dst)) &&
               (prod_reg == dot_dst || !register_read_outside_pair?(result, prod_reg, i, i + 1))
              result[i] = Instruction.encode_rrr(Opcode::Sys, SysSubOp::Nop.value, 0_u8, 0_u8, 0_u8)
              result[i + 1] = Instruction.encode_fused_madd(FusedMaddSubOp::DotProductVec2, dot_dst, inst1.a, inst1.b)
              i += 2
              next
            end
          end
        end

        i += 1
      end

      result
    end

    # Conservatively checks whether `reg` may be read by any instruction outside `[idx1, idx2]`,
    # ensuring peephole fusions never elide an intermediate destination register that remains live.
    private def register_read_outside_pair?(instructions : Array(Instruction), reg : UInt8, idx1 : Int32, idx2 : Int32) : Bool
      instructions.each_with_index do |inst, idx|
        next if idx == idx1 || idx == idx2
        case inst.opcode
        when Opcode::Sys, Opcode::LoadImm, Opcode::LoadConst, Opcode::Jump, Opcode::InlineAsm
          next
        when Opcode::Move
          return true if inst.a == reg || (inst.subop == MoveSubOp::Swap.value && inst.dst == reg)
        when Opcode::Add, Opcode::Sub, Opcode::Mul, Opcode::DivMod, Opcode::Bitwise, Opcode::Shift,
             Opcode::Compare, Opcode::FloatAlu, Opcode::Vec2Math, Opcode::Test, Opcode::LoadMem
          return true if inst.a == reg || inst.b == reg
        when Opcode::FusedMadd, Opcode::StoreMem
          return true if inst.dst == reg || inst.a == reg || inst.b == reg
        when Opcode::BranchZ, Opcode::LoopDecBr
          return true if inst.dst == reg
        when Opcode::BranchCmp
          return true if inst.dst == reg || inst.a == reg
        when Opcode::Return
          return true if inst.subop == ReturnSubOp::Val.value && inst.dst == reg
        when Opcode::Call
          return true if reg > inst.dst && reg.to_i32 <= inst.dst.to_i32 + 16
        when Opcode::CallNative, Opcode::FiberOp, Opcode::ChannelOp, Opcode::Ps2Hw
          return true if reg >= inst.a && reg.to_i32 <= inst.a.to_i32 + 16
        else
          return true if inst.dst == reg || inst.a == reg || inst.b == reg
        end
      end
      false
    end

    private def run_dead_code_elimination(instructions : Array(Instruction)) : Array(Instruction)
      result = instructions.dup
      jump_targets = collect_jump_targets(instructions)

      dead = false
      result.each_with_index do |inst, idx|
        if jump_targets.includes?(idx)
          dead = false
        end

        if inst.opcode == Opcode::Jump
          target = if inst.subop == JumpSubOp::JumpRel24.value
                     idx + 1 + inst.jump_offset24
                   else
                     idx + 1 + inst.branch_offset.to_i32
                   end
          if target == idx + 1
            result[idx] = Instruction.encode_rrr(Opcode::Sys, SysSubOp::Nop.value, 0_u8, 0_u8, 0_u8)
            next
          end
        end

        if dead
          result[idx] = Instruction.encode_rrr(Opcode::Sys, SysSubOp::Nop.value, 0_u8, 0_u8, 0_u8)
        elsif inst.opcode == Opcode::Return || inst.opcode == Opcode::Jump
          dead = true
        end
      end

      result
    end

    private def resolve_compacted_target(instructions : Array(Instruction), new_indices : Array(Int32), old_target : Int32, cur : Int32) : Int32
      t = old_target
      while t < instructions.size && t >= 0 && new_indices[t] == -1
        t += 1
      end
      if t >= instructions.size
        cur
      elsif t < 0
        0
      else
        new_indices[t]
      end
    end

    private def run_nop_compaction(instructions : Array(Instruction)) : Array(Instruction)
      has_nops = instructions.any? { |i| i.opcode == Opcode::Sys && i.subop == SysSubOp::Nop.value }
      return instructions unless has_nops

      new_indices = Array(Int32).new(instructions.size, -1)
      cur = 0
      instructions.each_with_index do |inst, old_idx|
        unless inst.opcode == Opcode::Sys && inst.subop == SysSubOp::Nop.value
          new_indices[old_idx] = cur
          cur += 1
        end
      end

      compacted = Array(Instruction).new(cur)

      instructions.each_with_index do |inst, old_idx|
        next if inst.opcode == Opcode::Sys && inst.subop == SysSubOp::Nop.value
        new_pc = new_indices[old_idx] + 1

        case inst.opcode
        when Opcode::Jump
          old_target = inst.subop == JumpSubOp::JumpRel24.value ? (old_idx + 1 + inst.jump_offset24) : (old_idx + 1 + inst.branch_offset.to_i32)
          new_target = resolve_compacted_target(instructions, new_indices, old_target, cur)
          if inst.subop == JumpSubOp::JumpRel24.value
            compacted << Instruction.encode_jump_rel24(new_target - new_pc)
          else
            compacted << Instruction.encode_branch_rel(Opcode::Jump, inst.subop, inst.dst, (new_target - new_pc).to_i16)
          end
        when Opcode::BranchZ
          new_target = resolve_compacted_target(instructions, new_indices, old_idx + 1 + inst.branch_offset.to_i32, cur)
          compacted << Instruction.encode_branch_rel(Opcode::BranchZ, inst.subop, inst.dst, (new_target - new_pc).to_i16)
        when Opcode::BranchCmp
          new_target = resolve_compacted_target(instructions, new_indices, old_idx + 1 + inst.offset8.to_i32, cur)
          compacted << Instruction.encode_branch_cmp(inst.subop, inst.dst, inst.a, (new_target - new_pc).to_i8)
        when Opcode::LoopDecBr
          new_target = resolve_compacted_target(instructions, new_indices, old_idx + 1 + inst.branch_offset.to_i32, cur)
          compacted << Instruction.encode_loop_dec_br(inst.subop, inst.dst, (new_target - new_pc).to_i16)
        when Opcode::CallNative
          if (inst.raw & 0xFF_u32) == NativeId::ExcPush.value.to_u32
            old_rel = (inst.dst.to_i32 << 8) | inst.a.to_i32
            new_target = resolve_compacted_target(instructions, new_indices, old_idx + 1 + old_rel, cur)
            new_rel = (new_target - new_pc).clamp(0, 65535)
            hi = ((new_rel >> 8) & 0xFF).to_u8
            lo = (new_rel & 0xFF).to_u8
            compacted << Instruction.new(Instruction.call_native_raw(hi, lo, NativeId::ExcPush))
          else
            compacted << inst
          end
        else
          compacted << inst
        end
      end

      compacted
    end

    private def collect_jump_targets(instructions : Array(Instruction)) : Set(Int32)
      targets = Set(Int32).new
      instructions.each_with_index do |inst, idx|
        case inst.opcode
        when Opcode::Jump
          target = inst.subop == JumpSubOp::JumpRel24.value ? (idx + 1 + inst.jump_offset24) : (idx + 1 + inst.branch_offset.to_i32)
          targets.add(target) if target >= 0 && target <= instructions.size
        when Opcode::BranchZ, Opcode::LoopDecBr
          target = idx + 1 + inst.branch_offset.to_i32
          targets.add(target) if target >= 0 && target <= instructions.size
        when Opcode::BranchCmp
          target = idx + 1 + inst.offset8.to_i32
          targets.add(target) if target >= 0 && target <= instructions.size
        when Opcode::CallNative
          if (inst.raw & 0xFF_u32) == NativeId::ExcPush.value.to_u32
            rel = (inst.dst.to_i32 << 8) | inst.a.to_i32
            target = idx + 1 + rel
            targets.add(target) if target >= 0 && target <= instructions.size
          end
        end
      end
      targets
    end
  end
end
