// Memory instructions: ld.x/st.x with sign extension, ixfr, fld/pfld/fst with
// auto-increment and wide-word placement, pst.d's pixel-mask byte enables, and flush.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003, December 1989):
//   Appendix A (ld.x, st.x, ixfr, fld, pfld, fst, pst.d, flush); pages B-2 and B-3 (immediate
//   offsets); section 5.4 (pfld size).
//
// Rule by rule, by section (240329-003; the May 1991 edition is the second source):
//   Appendix A  ld.x "idest <- mem.x (src1 + src2)", sign-extended; st.x "mem.x (src2 + #const)
//             <- isrc1ni" with the split constant.
//   page B-2  ld/st: with an immediate and bit 28 set, bit 0 of the immediate is forced to zero.
//   page B-3  fld/fst/pfld/pst/flush: bits 0 and 1 forced to zero; bit 2 too when bit 1 is clear.
//   page B-3  size code: 64-bit, 128-bit or 32-bit operand (fpWidth).
//   §5.4      fld does not advance the load pipe; a pfld cannot load a 128-bit operand (N10).
//   §7.4.2    fld, pfld and ixfr report an owed result exception only when their fdest overlaps it.
//   Appendix A  pst.d stores the pixels PM enables, then shifts PM right by 8/pixel size;
//             a store that faults has done neither.
//             Not from the manual: operand byte i goes to bus byte physical + 7 - i, the
//             NeXTdimension's lane wiring (MacXT, NeXTdimension CLEANROOM_II.md section 4.13).
//   §5.13     flush is suppressed in user mode; it replaces a data-cache block (DataCache.swift).
//   Appendix D  DAT is marked on ld.x, st.x, fld, fst, pst.d and pfld, not on flush.
// N11 rules, by section of data book 240874-001:
//   §10, §2.2.8 Table 2.6  pfld.q (LoadedOperand, stepLoad).
//   §2.5 (family manual Chapter 6)  ld.x/st.x in the DCCU page reach the DCCU (DetachedCCU.swift).

@usableFromInline enum LoadStoreOps {

    // MARK: operand size and offset rules

    /// ld.x / st.x: bit 28 clear is a byte; set, bit 0 picks long (4) over short (2).
    @inlinable @inline(__always) static func intWidth(_ opword: UInt32) -> UInt32 {
        opword & 0x1000_0000 == 0 ? 1 : 2 << (opword & 1)
    }

    /// Bit 28 set forces bit 0 of the immediate offset to zero.
    @inlinable @inline(__always) static func intDisplacement(_ constant: UInt32, _ opword: UInt32) -> UInt32 {
        constant & ~(opword >> 28 & 1)
    }

    /// fld/fst/pst/flush immediates: low two bits cleared, bit 2 too unless opword bit 1 is set.
    @inlinable @inline(__always) static func longDisplacement(_ constant: UInt32, _ opword: UInt32) -> UInt32 {
        constant & (opword & 2 != 0 ? ~3 : ~7)
    }

    /// Size code in bits 2..1: 0 → 8 bytes, 2 → 16 bytes, odd → 4 bytes.
    @inlinable @inline(__always) static func fpWidth(_ opword: UInt32) -> UInt32 {
        let code = opword >> 1 & 3
        return code & 1 != 0 ? 4 : 8 << (code >> 1)
    }

    @inlinable @inline(__always) static func floatAddress(_ cpu: inout i860Xp, _ opword: UInt32, size: UInt32) -> UInt32 {
        let offset = opword & Consts.constantOperand != 0
            ? longDisplacement(i860Xp.immediate(opword), opword)
            : cpu.r[i860Xp.src1(opword)]
        return offset &+ cpu.rightOperand(opword)
    }

    /// The base register takes the effective address when bit 0 asks for it.
    @inlinable @inline(__always) static func autoIncrement(_ cpu: inout i860Xp, _ opword: UInt32, to address: UInt32) {
        if opword & 1 != 0 { cpu.setR(i860Xp.src2(opword), address) }
    }

    // MARK: integer loads and stores

    @inlinable static func loadInteger<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, memory: inout Bus) {
        let size = intWidth(opword)
        let base = cpu.rightOperand(opword)
        let offset = opword & Consts.constantOperand != 0
            ? intDisplacement(i860Xp.immediate(opword), opword)
            : cpu.r[i860Xp.src1(opword)]
        if let register = DetachedCCU.register(&cpu, offset &+ base) {
            return DetachedCCU.loadInteger(&cpu, opword, at: offset &+ base, register, size: size, memory: &memory)
        }
        guard let physical = cpu.dataAddress(offset &+ base, write: false, size: size, memory: &memory) else { return }
        let value: UInt32
        switch size {
        case 1: value = UInt32(bitPattern: Int32(Int8(bitPattern: cpu.read8(physical, memory: &memory))))
        case 2: value = UInt32(bitPattern: Int32(Int16(bitPattern: cpu.read16(physical, memory: &memory))))
        default: value = cpu.read32(physical, memory: &memory)
        }
        cpu.setR(i860Xp.dest(opword), value)
    }

    @inlinable static func storeInteger<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, memory: inout Bus) {
        let size = intWidth(opword)
        let address = intDisplacement(i860Xp.joinedImmediate(opword), opword) &+ cpu.rightOperand(opword)
        let value = cpu.r[i860Xp.src1(opword)]
        if let register = DetachedCCU.register(&cpu, address) {
            return DetachedCCU.storeInteger(&cpu, value, at: address, register, size: size, memory: &memory)
        }
        guard let physical = cpu.dataAddress(address, write: true, size: size, memory: &memory) else { return }
        switch size {
        case 1: DataPort.write8(&cpu, UInt8(truncatingIfNeeded: value), physical, memory: &memory)
        case 2: DataPort.write16(&cpu, UInt16(truncatingIfNeeded: value), physical, memory: &memory)
        default: DataPort.store32(&cpu, value, physical, memory: &memory)
        }
    }

    // MARK: integer → FP transfer

    @inlinable static func transferToFloat(_ cpu: inout i860Xp, _ opword: UInt32) {
        let target = i860Xp.dest(opword)
        if cpu.resultExceptionTaken(overlapping: target..<target + 1) { return }
        cpu.setFS(target, cpu.r[i860Xp.src1(opword)])
    }

    // MARK: fld / pfld / fst

    @inlinable static func floatLoad<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, memory: inout Bus) {
        let size = fpWidth(opword)
        let address = floatAddress(&cpu, opword, size: size)
        let target = i860Xp.dest(opword)
        let words = Int(size / 4)
        if cpu.resultExceptionTaken(overlapping: target..<target + words) { return }
        autoIncrement(&cpu, opword, to: address)
        guard let physical = cpu.dataAddress(address, write: false, size: size, memory: &memory) else { return }

        if opword & 0x4000_0000 != 0 {
            return FPPipes.stepLoad(&cpu, pipelinedOperand(&cpu, words: words, at: physical, memory: &memory), into: target)
        }
        if size == 4 {
            cpu.setFS(target, cpu.read32(physical, memory: &memory))
        } else {
            // Word k into f(target+k); anything past f31 falls away.
            for k in 0..<min(words, 32 - target) {
                cpu.setFS(target + k, DataPort.busRead(&cpu, cpu.laneAddress(physical, UInt32(k)), size: 4, memory: &memory))
            }
        }
    }

    /// The operand of a pfld, from the bus or from a modified data-cache line. The longs are read
    /// in address order; the first of each 8-byte granule holds its more significant word.
    @inlinable static func pipelinedOperand<Bus: i860XpBus>(_ cpu: inout i860Xp, words: Int, at physical: UInt32,
                                                          memory: inout Bus) -> LoadedOperand {
        var operand = LoadedOperand(words: words)
        if words == 1 {
            operand[0] = DataPort.busRead(&cpu, DataPort.Lane.long.busAddress(&cpu, physical), size: 4, pipelined: true, memory: &memory)
            return operand
        }
        for long in 0..<words {
            operand[long ^ 1] = DataPort.busRead(&cpu, physical &+ UInt32(long * 4), size: 4, pipelined: true, memory: &memory)
        }
        return operand
    }

    @inlinable static func floatStore<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, memory: inout Bus) {
        if cpu.resultExceptionTaken() { return }
        let size = fpWidth(opword)
        let address = floatAddress(&cpu, opword, size: size)
        let source = i860Xp.dest(opword)
        autoIncrement(&cpu, opword, to: address)
        guard let physical = cpu.dataAddress(address, write: true, size: size, memory: &memory) else { return }
        if size == 4 {
            DataPort.store32(&cpu, cpu.f[source], physical, memory: &memory)
            return
        }
        // Registers beyond f31 store as zero.
        for k in 0..<Int(size / 4) {
            let fetchWord = source + k <= 31 ? cpu.f[source + k] : 0
            DataPort.busWrite(&cpu, fetchWord, cpu.laneAddress(physical, UInt32(k)), size: 4, memory: &memory)
        }
    }

    // MARK: pst.d

    /// The bytes PM enables for one pst.d, and PM after its shift: one PM bit for each pixel of
    /// 1, 2 or 4 bytes (Table 3-1). PS 3 is undefined; it is taken as one 8-byte pixel.
    @inlinable static func pixelEnables(pixelSize: UInt32, mask pm: UInt32) -> (bytes: UInt32, remaining: UInt32) {
        let width: UInt32 = 1 << pixelSize
        var bytes: UInt32 = 0
        for byte in 0..<8 as Range<UInt32> where pm >> (byte / width) & 1 != 0 { bytes |= 1 << byte }
        return (bytes, pm >> (8 / width))
    }

    @inlinable static func pixelStore<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, memory: inout Bus) {
        if cpu.resultExceptionTaken() { return }
        let address = longDisplacement(i860Xp.immediate(opword), opword) &+ cpu.rightOperand(opword)
        autoIncrement(&cpu, opword, to: address)
        // A faulting pst.d is executed again, and a handler is told to undo only the autoincrement
        // (240875-001 §10.1.4), so PM must still select the same pixels: it shifts after the check.
        guard let physical = cpu.dataAddress(address, write: true, size: 8, memory: &memory) else { return }
        let psr = cpu.c[.psr]
        let (bytes, remaining) = pixelEnables(pixelSize: (psr & Consts.psrPS) >> Consts.psrPSShift, mask: psr >> Consts.psrPMShift)
        cpu.c[.psr] = psr & ~Consts.psrPM | remaining << Consts.psrPMShift

        // Each half of the operand: whole if all its bytes are enabled, else byte by byte.
        // Operand byte i is the bus's byte physical + 7 - i.
        let value = cpu.fPair(i860Xp.dest(opword))
        for half in 0..<2 as Range<UInt32> {
            let enabled = bytes >> (half * 4) & 0xF
            let word = UInt32(truncatingIfNeeded: value >> (32 * UInt64(half)))
            if enabled == 0xF {
                DataPort.busWrite(&cpu, word, cpu.laneAddress(physical, half), size: 4, memory: &memory)
                continue
            }
            for byte in 0..<4 as Range<UInt32> where enabled >> byte & 1 != 0 {
                DataPort.busWrite(&cpu, word >> (8 * byte) & 0xFF, physical &+ 7 &- (half * 4 + byte), size: 1, memory: &memory)
            }
        }
    }

    // MARK: flush

    /// Suppressed in user mode. Writes back and invalidates a data-cache line (DataCacheUnit.flush).
    @inlinable static func flush<Bus: i860XpBus>(_ cpu: inout i860Xp, _ opword: UInt32, memory: inout Bus) {
        guard !cpu.c.psr(Consts.psrU) else { return }
        let address = longDisplacement(i860Xp.immediate(opword), opword) &+ cpu.rightOperand(opword)
        DataCacheUnit.flush(&cpu, address, memory: &memory)
        if opword & 1 != 0 { cpu.setR(i860Xp.src2(opword), address) }
    }
}
