//
//  SMC.swift
//  FanGuard
//
//  Adapted from Stats (https://github.com/exelban/stats), SMC/smc.swift
//  Copyright © 2021 Serhiy Mytrovtsiy. MIT License — see THIRD_PARTY_LICENSES.md.
//
//  Reading keys works as a normal user. Writing (fan control) requires root,
//  so the write paths are only exercised by the privileged helper.
//

import Foundation
import IOKit

// MARK: - Kernel structures (layout must match AppleSMC's user client exactly)

private enum SMCSelector: UInt8 {
    case kernelIndex = 2
    case readBytes = 5
    case writeBytes = 6
    case readIndex = 8
    case readKeyInfo = 9
}

private struct SMCKeyData_t {
    typealias SMCBytes_t = (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
                            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8)

    struct vers_t {
        var major: CUnsignedChar = 0
        var minor: CUnsignedChar = 0
        var build: CUnsignedChar = 0
        var reserved: CUnsignedChar = 0
        var release: CUnsignedShort = 0
    }

    struct LimitData_t {
        var version: UInt16 = 0
        var length: UInt16 = 0
        var cpuPLimit: UInt32 = 0
        var gpuPLimit: UInt32 = 0
        var memPLimit: UInt32 = 0
    }

    struct keyInfo_t {
        var dataSize: IOByteCount32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
    }

    var key: UInt32 = 0
    var vers = vers_t()
    var pLimitData = LimitData_t()
    var keyInfo = keyInfo_t()
    var padding: UInt16 = 0
    var result: UInt8 = 0
    var status: UInt8 = 0
    var data8: UInt8 = 0
    var data32: UInt32 = 0
    var bytes: SMCBytes_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                             0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
}

/// A raw SMC key value.
struct SMCValue {
    let key: String
    var dataSize: UInt32 = 0
    var dataType: String = ""
    var bytes: [UInt8]

    init(key: String, dataSize: UInt32 = 0, dataType: String = "", bytes: [UInt8] = [UInt8](repeating: 0, count: 32)) {
        self.key = key
        self.dataSize = dataSize
        self.dataType = dataType
        self.bytes = bytes
    }
}

/// Cached metadata for an SMC key (fixed for the lifetime of the OS).
struct SMCKeyInfo {
    let dataSize: IOByteCount32
    let dataType: FourCharCode
}

extension FourCharCode {
    static let smcFloat = FourCharCode(smcKey: "flt ")
    static let smcUI8   = FourCharCode(smcKey: "ui8 ")
    static let smcUI16  = FourCharCode(smcKey: "ui16")
    static let smcUI32  = FourCharCode(smcKey: "ui32")
    static let smcFPE2  = FourCharCode(smcKey: "fpe2")
    static let smcSP78  = FourCharCode(smcKey: "sp78")

    init(smcKey: String) {
        self = smcKey.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }

    var smcString: String {
        let chars = [self >> 24, self >> 16, self >> 8, self].map { UInt8($0 & 0xff) }
        return String(decoding: chars, as: UTF8.self)
    }

    /// True when the first two ASCII bytes of the 4-byte key match `first` and `second`.
    func hasPrefix(_ first: UInt8, _ second: UInt8) -> Bool {
        UInt8((self >> 24) & 0xff) == first && UInt8((self >> 16) & 0xff) == second
    }
}

// MARK: - SMC

final class SMC {
    private var conn: io_connect_t = 0
    private let lock = NSLock()
    private var keyInfoCache: [FourCharCode: SMCKeyInfo] = [:]
    private var lowerCaseModeKey: Bool?

    var isOpen: Bool { conn != 0 }

    init() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else {
            fgLog("FanGuard: AppleSMC service not found")
            return
        }
        defer { IOObjectRelease(service) }
        if IOServiceOpen(service, mach_task_self_, 0, &conn) != kIOReturnSuccess {
            fgLog("FanGuard: IOServiceOpen(AppleSMC) failed")
            conn = 0
        }
    }

    deinit {
        if conn != 0 { IOServiceClose(conn) }
    }

    // MARK: Low level

    /// Returns cached (or freshly queried) metadata for a 4-byte SMC key.
    func keyInfo(_ code: FourCharCode) -> SMCKeyInfo? {
        guard isOpen else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return keyInfoLocked(code)
    }

    func read(_ key: String) -> SMCValue? {
        guard key.utf8.count == 4, isOpen else { return nil }
        let code = FourCharCode(smcKey: key)
        lock.lock()
        defer { lock.unlock() }

        guard let info = keyInfoLocked(code),
              let output = readBytesLocked(code, size: info.dataSize) else { return nil }

        let bytes = withUnsafeBytes(of: output.bytes) { Array($0.prefix(32)) }
        return SMCValue(key: key, dataSize: info.dataSize, dataType: info.dataType.smcString, bytes: bytes)
    }

    @discardableResult
    func write(_ value: SMCValue) -> Bool {
        guard value.key.utf8.count == 4, isOpen else { return false }
        lock.lock()
        defer { lock.unlock() }

        var input = SMCKeyData_t()
        var output = SMCKeyData_t()
        input.key = FourCharCode(smcKey: value.key)
        input.data8 = SMCSelector.writeBytes.rawValue
        input.keyInfo.dataSize = value.dataSize
        withUnsafeMutableBytes(of: &input.bytes) { raw in
            for i in 0..<min(32, value.bytes.count) { raw[i] = value.bytes[i] }
        }
        // IOKit can succeed while the SMC firmware still rejects the write.
        return call(&input, &output) == kIOReturnSuccess && output.result == 0
    }

    private func keyInfoLocked(_ code: FourCharCode) -> SMCKeyInfo? {
        if let cached = keyInfoCache[code] { return cached }
        var input = SMCKeyData_t()
        var output = SMCKeyData_t()
        input.key = code
        input.data8 = SMCSelector.readKeyInfo.rawValue
        guard call(&input, &output) == kIOReturnSuccess, output.result == 0 else { return nil }
        let size = output.keyInfo.dataSize
        guard size > 0, size <= 32 else { return nil }
        let info = SMCKeyInfo(dataSize: size, dataType: output.keyInfo.dataType)
        keyInfoCache[code] = info
        return info
    }

    private func readBytesLocked(_ code: FourCharCode, size: IOByteCount32) -> SMCKeyData_t? {
        var input = SMCKeyData_t()
        var output = SMCKeyData_t()
        input.key = code
        input.keyInfo.dataSize = size
        input.data8 = SMCSelector.readBytes.rawValue
        guard call(&input, &output) == kIOReturnSuccess, output.result == 0 else { return nil }
        return output
    }

    private func call(_ input: inout SMCKeyData_t, _ output: inout SMCKeyData_t) -> kern_return_t {
        let inputSize = MemoryLayout<SMCKeyData_t>.stride
        var outputSize = MemoryLayout<SMCKeyData_t>.stride
        return IOConnectCallStructMethod(conn, UInt32(SMCSelector.kernelIndex.rawValue),
                                         &input, inputSize, &output, &outputSize)
    }

    // MARK: Decoding

    func double(_ key: String) -> Double? {
        guard key.utf8.count == 4 else { return nil }
        return double(FourCharCode(smcKey: key))
    }

    func double(_ code: FourCharCode) -> Double? {
        guard isOpen else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return doubleLocked(code)
    }

    /// Reads a batch of float keys under a single lock acquisition and returns the maximum
    /// value within `range` with zero heap allocations.
    func maxDouble(_ codes: [FourCharCode], in range: ClosedRange<Double>) -> Double? {
        guard isOpen, !codes.isEmpty else { return nil }
        lock.lock()
        defer { lock.unlock() }
        var best: Double?
        for code in codes {
            guard let v = doubleLocked(code), range.contains(v) else { continue }
            if let current = best {
                if v > current { best = v }
            } else {
                best = v
            }
        }
        return best
    }

    private func doubleLocked(_ code: FourCharCode) -> Double? {
        guard let info = keyInfoLocked(code),
              let output = readBytesLocked(code, size: info.dataSize) else { return nil }
        return withUnsafeBytes(of: output.bytes) { raw -> Double? in
            switch info.dataType {
            case .smcFloat where info.dataSize >= 4:
                return Double(raw.loadUnaligned(as: Float.self))
            case .smcUI8 where info.dataSize >= 1:
                return Double(raw[0])
            case .smcUI16 where info.dataSize >= 2:
                return Double(UInt16(raw[0]) << 8 | UInt16(raw[1]))
            case .smcUI32 where info.dataSize >= 4:
                return Double(UInt32(raw[0]) << 24 | UInt32(raw[1]) << 16 | UInt32(raw[2]) << 8 | UInt32(raw[3]))
            case .smcFPE2 where info.dataSize >= 2:
                return Double((Int(raw[0]) << 6) + (Int(raw[1]) >> 2))
            case .smcSP78 where info.dataSize >= 2:
                return Double(Int16(bitPattern: UInt16(raw[0]) << 8 | UInt16(raw[1]))) / 256
            default:
                return nil
            }
        }
    }

    /// Enumerates every 4-byte key code the SMC exposes. Slow-ish (~thousands of calls); call once.
    func allKeyCodes() -> [FourCharCode] {
        guard let count = double("#KEY") else { return [] }
        var keys: [FourCharCode] = []
        keys.reserveCapacity(Int(count))
        lock.lock()
        defer { lock.unlock() }
        for i in 0..<Int(count) {
            var input = SMCKeyData_t()
            var output = SMCKeyData_t()
            input.data8 = SMCSelector.readIndex.rawValue
            input.data32 = UInt32(i)
            if call(&input, &output) == kIOReturnSuccess, output.result == 0 {
                keys.append(output.key)
            }
        }
        return keys
    }

    /// Enumerates every key the SMC exposes as strings.
    func allKeys() -> [String] {
        allKeyCodes().map(\.smcString)
    }

    // MARK: Fans (read)

    var fanCount: Int { Int(double("FNum") ?? 0) }
    func fanActual(_ id: Int) -> Double { double("F\(id)Ac") ?? 0 }
    func fanMin(_ id: Int) -> Double { double("F\(id)Mn") ?? 0 }
    func fanMax(_ id: Int) -> Double { double("F\(id)Mx") ?? 0 }
    func fanTarget(_ id: Int) -> Double { double("F\(id)Tg") ?? 0 }

    /// Some Apple Silicon machines use `F0md`, others `F0Md`.
    func fanModeKey(_ id: Int) -> String {
        #if arch(arm64)
        if lowerCaseModeKey == nil {
            lowerCaseModeKey = read("F0md") != nil
        }
        return lowerCaseModeKey! ? "F\(id)md" : "F\(id)Md"
        #else
        return "F\(id)Md"
        #endif
    }

    /// true when the fan is in forced/manual mode.
    func fanIsForced(_ id: Int) -> Bool {
        read(fanModeKey(id))?.bytes[0] == 1
    }

    // MARK: Fans (write — root only)

    /// Put a fan in forced (manual) mode.
    func setFanForced(_ id: Int) -> Bool {
        guard (0...9).contains(id) else { return false }
        #if arch(arm64)
        return unlockFanControl(id)
        #else
        if var mode = read("F\(id)Md") {
            mode.bytes[0] = 1
            guard write(mode) else { return false }
        }
        return setIntelForcedBit(id, forced: true)
        #endif
    }

    /// Set target RPM (the fan must already be forced). Clamped to the fan's max.
    func setFanTarget(_ id: Int, rpm: Double) -> Bool {
        guard (0...9).contains(id), rpm >= 0 else { return false }
        let maxRPM = fanMax(id)
        let speed = maxRPM > 0 ? min(rpm, maxRPM) : rpm
        guard var target = read("F\(id)Tg") else { return false }

        switch target.dataType {
        case "flt ":
            let bytes = withUnsafeBytes(of: Float(speed), Array.init)
            target.bytes.replaceSubrange(0..<4, with: bytes)
        case "fpe2":
            let s = Int(speed)
            guard s <= 16383 else { return false }
            target.bytes[0] = UInt8(s >> 6)
            target.bytes[1] = UInt8((s << 2) & 0xff)
        default:
            fgLog("FanGuard: unsupported fan target type \(target.dataType)")
            return false
        }
        return writeWithRetry(target)
    }

    /// Return a fan to automatic (system-managed) mode.
    func setFanAutomatic(_ id: Int) -> Bool {
        guard (0...9).contains(id) else { return false }
        #if arch(arm64)
        var ok = true
        if var mode = read(fanModeKey(id)), mode.bytes[0] != 0 {
            mode.bytes[0] = 0
            ok = writeWithRetry(mode)
        }
        if var target = read("F\(id)Tg"), target.dataType == "flt " {
            target.bytes.replaceSubrange(0..<4, with: [0, 0, 0, 0])
            _ = write(target)
        }
        return ok
        #else
        if var mode = read("F\(id)Md") {
            mode.bytes[0] = 0
            _ = write(mode)
        }
        return setIntelForcedBit(id, forced: false)
        #endif
    }

    /// Hand fan control back to thermalmonitord (clears `Ftst` on M1–M4).
    func resetFanControl() -> Bool {
        #if arch(arm64)
        guard var ftst = read("Ftst") else { return true } // M5+: no Ftst
        if ftst.bytes[0] == 0 { return true }
        ftst.bytes[0] = 0
        return writeWithRetry(ftst)
        #else
        return true
        #endif
    }

    // MARK: Private helpers

    private func writeWithRetry(_ value: SMCValue, attempts: Int = 10, delayMicros: UInt32 = 50_000) -> Bool {
        for attempt in 0..<attempts {
            if write(value) { return true }
            if attempt < attempts - 1 { usleep(delayMicros) }
        }
        fgLog("FanGuard: write \(value.key) failed after \(attempts) attempts")
        return false
    }

    #if arch(arm64)
    private func unlockFanControl(_ id: Int) -> Bool {
        let modeKey = fanModeKey(id)
        guard var mode = read(modeKey) else { return false }
        mode.bytes[0] = 1

        // Direct mode write (works on M5+, and on some M1–M4 / macOS combos).
        if write(mode) { return true }

        // Fallback for M1–M4: set Ftst so thermalmonitord yields control.
        guard var ftst = read("Ftst") else { return false }
        if ftst.bytes[0] == 1 {
            return writeWithRetry(mode, attempts: 20, delayMicros: 100_000)
        }
        ftst.bytes[0] = 1
        guard writeWithRetry(ftst, attempts: 100) else { return false }
        usleep(3_000_000) // give thermalmonitord time to let go
        return writeWithRetry(mode, attempts: 300, delayMicros: 100_000)
    }
    #else
    private func setIntelForcedBit(_ id: Int, forced: Bool) -> Bool {
        guard var fs = read("FS! ") else { return true }
        let current = UInt16(fs.bytes[0]) << 8 | UInt16(fs.bytes[1])
        let bit = UInt16(1) << id
        let updated = forced ? current | bit : current & ~bit
        if updated == current { return true }
        fs.bytes[0] = UInt8(updated >> 8)
        fs.bytes[1] = UInt8(updated & 0xff)
        return write(fs)
    }
    #endif
}
