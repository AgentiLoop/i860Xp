// Primary opcode decoder: routes the top six bits of an instruction word to the memory,
// control, branch, integer, logical and floating-point handlers.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Appendix B (primary opcode map, REG and CTRL formats, page B-5 core escape).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Appendix B  the primary opcode map (OpcodeMapTests checks every value against its REG table).
//   Appendix A  each routed handler's definition; reserved encodings take the IT trap, as Appendix A
//             gives for trap itself.
// N11 rules, by section of data book 240874-001:
//   §2.2.4    PT/PI and the AI marker are applied in executeN11 (Model.swift).

@usableFromInline enum Dispatcher {
    /// The four logical operations of opcodes 0x30–0x3F, chosen by opcode bits 3..2.
    @usableFromInline enum Logic: UInt32 {
        case and = 0, andNot = 1, or = 2, xor = 3

        /// Opcode bits 3..2 name the operation; every 2-bit value is one of the four.
        @inlinable init(selector: UInt32) {
            switch selector & 3 {
            case 0: self = .and
            case 1: self = .andNot
            case 2: self = .or
            default: self = .xor
            }
        }

        @inlinable func apply(_ a: UInt32, _ b: UInt32) -> UInt32 {
            switch self {
            case .and: a & b
            case .andNot: ~a & b
            case .or: a | b
            case .xor: a ^ b
            }
        }
    }

    /// The first operand of a logical op, chosen by opcode bits 1..0 (form 2 does not exist).
    @inlinable static func logicOperand(_ cpu: inout i860Xp, _ opword: UInt32, form: UInt32) -> UInt32? {
        switch form {
        case 0: cpu.r[InstructionWord(opword).source1]
        case 1: opword & 0xFFFF
        case 3: (opword & 0xFFFF) << 16
        default: nil
        }
    }

    @inlinable static func runWord<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, memory: inout Bus) {
        executeN11(&cpu, opword, memory: &memory)
    }

    /// XP pipeline-use gate and autoincrement trap marker.
    @inlinable static func executeN11<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, memory: inout Bus) {
        let opcode = opword >> 26
        let usesPipes = opcode == 0x12 || opcode == 0x18 || opcode == 0x19
        if !usesPipes || N11Features.admitPipelineUse(&cpu, opword, loading: opcode != 0x12) {
            dispatch(&cpu, opword, memory: &memory)
        }
        if cpu.completion.isTrap && N11Features.autoIncrements(opword) { cpu.aiTrapped = true }
    }

    /// The quiet lane always applies XP pipeline and trap-marker rules.
    @inlinable @inline(never) static func runQuiet<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, memory: inout Bus) {
        runQuietLaneN11(&cpu, opword, memory: &memory)
    }

    /// Only opcodes in `n11Extras` need checks around the flat jump.

    @inlinable @inline(never) static func runQuietLaneN11<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, memory: inout Bus) {
        if n11Extras & 1 << UInt64(opword >> 26) != 0 { return runQuietN11(&cpu, opword, memory: &memory) }
        flatDecode(&cpu, opword, memory: &memory)
    }

    /// The opcodes whose word on the N11 is more than the flat jump: the FP escape and pfld (the
    /// pipeline-use gate), and those that may leave the autoincrement marker, which executeN11
    /// sets after the word: the autoincrementing loads and stores and bla, and the branches with a
    /// delay slot (the marker is the branch's, whatever its slot raised).
    @inlinable static var n11Extras: UInt64 { 0x00002000AF0DAF00 }

    /// The N11's extras around the flat jump: executeN11's pipeline-use gate, and the autoincrement note after the word. The note comes
    /// after, so the jump is a call of its own here (runFlat) and this stays a thin frame.
    @inlinable @inline(never) static func runQuietN11<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, memory: inout Bus) {
        let opcode = opword >> 26
        let usesPipes = opcode == 0x12 || opcode == 0x18 || opcode == 0x19
        if !usesPipes || N11Features.admitPipelineUse(&cpu, opword, loading: opcode != 0x12) {
            runFlat(&cpu, opword, memory: &memory)
        }
        if cpu.completion.isTrap && N11Features.autoIncrements(opword) { cpu.aiTrapped = true }
    }

    @inlinable @inline(never) static func runFlat<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, memory: inout Bus) {
        flatDecode(&cpu, opword, memory: &memory)
    }

    @inlinable @inline(__always) static func flatDecode<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, memory: inout Bus) {
        let word = InstructionWord(opword)
        @inline(__always) func logic(_ result: UInt32) { IntegerOps.logic(&cpu, opword, result) }
        switch opword >> 26 {
        case 0x00, 0x01, 0x04, 0x05: LoadStoreOps.loadInteger(&cpu, opword, memory: &memory)
        case 0x03, 0x07: LoadStoreOps.storeInteger(&cpu, opword, memory: &memory)
        case 0x02: LoadStoreOps.transferToFloat(&cpu, opword)
        case 0x08, 0x09, 0x18, 0x19: LoadStoreOps.floatLoad(&cpu, opword, memory: &memory)
        case 0x0A, 0x0B: LoadStoreOps.floatStore(&cpu, opword, memory: &memory)
        case 0x0F: LoadStoreOps.pixelStore(&cpu, opword, memory: &memory)
        case 0x12: FPDispatch.floatingPoint(&cpu, opword)
        case 0x14: BranchOps.compareBranch(&cpu, opword, cpu.r[word.source1], equal: false)
        case 0x15: BranchOps.compareBranch(&cpu, opword, UInt32(word.source1), equal: false)
        case 0x16: BranchOps.compareBranch(&cpu, opword, cpu.r[word.source1], equal: true)
        case 0x17: BranchOps.compareBranch(&cpu, opword, UInt32(word.source1), equal: true)
        case 0x1A: BranchOps.settle(&cpu, BranchOps.branch(&cpu, opword, linking: false), memory: &memory)
        case 0x1B: BranchOps.settle(&cpu, BranchOps.branch(&cpu, opword, linking: true), memory: &memory)
        case 0x1C: BranchOps.branchOnCC(&cpu, opword, when: true)
        case 0x1E: BranchOps.branchOnCC(&cpu, opword, when: false)
        case 0x1D: if let jump = BranchOps.branchOnCCTaken(&cpu, opword, when: true) { BranchOps.settle(&cpu, jump, memory: &memory) }
        case 0x1F: if let jump = BranchOps.branchOnCCTaken(&cpu, opword, when: false) { BranchOps.settle(&cpu, jump, memory: &memory) }
        case 0x20, 0x21: IntegerOps.addUnsigned(&cpu, opword)
        case 0x22, 0x23: IntegerOps.subtractUnsigned(&cpu, opword)
        case 0x24, 0x25: IntegerOps.addSigned(&cpu, opword)
        case 0x26, 0x27: IntegerOps.subtractSigned(&cpu, opword)
        case 0x28, 0x29: IntegerOps.shiftLeft(&cpu, opword)
        case 0x2A, 0x2B: IntegerOps.shiftRight(&cpu, opword)
        case 0x2C: IntegerOps.shiftRightDouble(&cpu, opword)
        case 0x2D: BranchOps.settle(&cpu, BranchOps.branchLoop(&cpu, opword), memory: &memory)
        case 0x2E, 0x2F: IntegerOps.shiftRightArithmetic(&cpu, opword)
        case 0x30: logic(cpu.r[word.source1] & cpu.r[word.source2])
        case 0x31: logic(opword & 0xFFFF & cpu.r[word.source2])
        case 0x33: logic((opword & 0xFFFF) << 16 & cpu.r[word.source2])
        case 0x34: logic(~cpu.r[word.source1] & cpu.r[word.source2])
        case 0x35: logic(~(opword & 0xFFFF) & cpu.r[word.source2])
        case 0x37: logic(~((opword & 0xFFFF) << 16) & cpu.r[word.source2])
        case 0x38: logic(cpu.r[word.source1] | cpu.r[word.source2])
        case 0x39: logic(opword & 0xFFFF | cpu.r[word.source2])
        case 0x3B: logic((opword & 0xFFFF) << 16 | cpu.r[word.source2])
        case 0x3C: logic(cpu.r[word.source1] ^ cpu.r[word.source2])
        case 0x3D: logic(opword & 0xFFFF ^ cpu.r[word.source2])
        case 0x3F: logic((opword & 0xFFFF) << 16 ^ cpu.r[word.source2])
        default: dispatch(&cpu, opword, memory: &memory)
        }
    }

    @inlinable static func dispatch<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, memory: inout Bus) {
        let opcode = opword >> 26
        switch opcode {
        case 0x30...0x3F: logical(&cpu, opword, opcode)
        case 0x20...0x2F: integer(&cpu, opword, opcode, memory: &memory)
        case 0x10...0x1F: control(&cpu, opword, opcode, memory: &memory)
        default: memoryGroup(&cpu, opword, opcode, memory: &memory)
        }
    }

    // MARK: 0x00–0x0F and the pfld pair

    @inlinable static func memoryGroup<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, _ opcode: UInt32,
                                                     memory: inout Bus) {
        switch opcode {
        case 0x00, 0x01, 0x04, 0x05: LoadStoreOps.loadInteger(&cpu, opword, memory: &memory)
        case 0x03, 0x07: LoadStoreOps.storeInteger(&cpu, opword, memory: &memory)
        case 0x02: LoadStoreOps.transferToFloat(&cpu, opword)
        case 0x08, 0x09: LoadStoreOps.floatLoad(&cpu, opword, memory: &memory)
        case 0x0A, 0x0B: LoadStoreOps.floatStore(&cpu, opword, memory: &memory)
        case 0x0C: ControlRegisterOps.loadControl(&cpu, opword)
        case 0x0D: LoadStoreOps.flush(&cpu, opword, memory: &memory)
        case 0x0E: cpu.storeControl(opword)
        case 0x0F: cpu.pixelStore(opword, memory: &memory)
        default: cpu.unrecognized()
        }
    }

    // MARK: 0x10–0x1F

    /// `opcode` is in this row of the opcode map; its low four bits tell the sixteen apart.
    @inlinable static func control<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, _ opcode: UInt32,
                                                 memory: inout Bus) {
        switch opcode & 15 {
        case 0: BranchOps.settle(&cpu, BranchOps.branchIndirect(&cpu, opword), memory: &memory)
        case 1: cpu.unrecognized() // trap
        case 2: cpu.floatingPoint(opword)
        case 3: BranchOps.coreEscape(&cpu, opword, memory: &memory)
        case 4...7:
            // bit 1 picks bte over btne, bit 0 the 5-bit constant over a register
            let value = opcode & 1 != 0 ? UInt32(InstructionWord(opword).source1) : cpu.r[InstructionWord(opword).source1]
            BranchOps.compareBranch(&cpu, opword, value, equal: opcode & 2 != 0)
        case 8, 9: LoadStoreOps.floatLoad(&cpu, opword, memory: &memory) // pfld
        // br and call: bit 0 links. The four conditional branches: bit 1 clear branches on CC set.
        case 10, 11: BranchOps.settle(&cpu, BranchOps.branch(&cpu, opword, linking: opcode & 1 != 0), memory: &memory)
        case 12, 14: BranchOps.branchOnCC(&cpu, opword, when: opcode & 2 == 0)
        default: // bc.t, bnc.t
            if let jump = BranchOps.branchOnCCTaken(&cpu, opword, when: opcode & 2 == 0) { BranchOps.settle(&cpu, jump, memory: &memory) }
        }
    }

    // MARK: 0x20–0x2F

    @inlinable static func integer<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, _ opcode: UInt32,
                                                 memory: inout Bus) {
        switch opcode {
        case 0x2C: IntegerOps.shiftRightDouble(&cpu, opword)
        case 0x2D: BranchOps.settle(&cpu, BranchOps.branchLoop(&cpu, opword), memory: &memory)
        default:
            // pairs: register form and constant form share the handler (bit 26 is read by leftOperand)
            switch opcode >> 1 & 7 {
            case 0: IntegerOps.addUnsigned(&cpu, opword)
            case 1: IntegerOps.subtractUnsigned(&cpu, opword)
            case 2: IntegerOps.addSigned(&cpu, opword)
            case 3: IntegerOps.subtractSigned(&cpu, opword)
            case 4: IntegerOps.shiftLeft(&cpu, opword)
            case 5: IntegerOps.shiftRight(&cpu, opword)
            default: IntegerOps.shiftRightArithmetic(&cpu, opword) // 0x2E, 0x2F
            }
        }
    }

    // MARK: 0x30–0x3F

    @inlinable static func logical(_ cpu: inout i860Xp, _ opword: UInt32, _ opcode: UInt32) {
        guard let first = logicOperand(&cpu, opword, form: opcode & 3) else { return cpu.unrecognized() }
        let operation = Logic(selector: opcode >> 2)
        IntegerOps.logic(&cpu, opword, operation.apply(first, cpu.rightOperand(opword)))
    }
}
