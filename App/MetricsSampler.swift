//
//  MetricsSampler.swift
//  FanGuard
//
//  Reads CPU %, GPU %, temperatures and fan RPM. No root required.
//

import Foundation
import IOKit

struct FanReading: Identifiable {
    let id: Int
    let rpm: Double
    let maxRPM: Double
}

struct Metrics {
    var cpuUsage: Double?      // 0–100
    var gpuUsage: Double?      // 0–100
    var cpuTemp: Double?       // hottest CPU sensor, °C
    var gpuTemp: Double?       // hottest GPU sensor, °C
    var fans: [FanReading] = []

    var maxTemp: Double? {
        [cpuTemp, gpuTemp].compactMap { $0 }.max()
    }
}

final class MetricsSampler {
    private let smc = SMC()
    private var previousTicks: (busy: UInt64, total: UInt64)?
    private let cpuTempKeys: [FourCharCode]
    private let gpuTempKeys: [FourCharCode]
    private let fanActualKeys: [FourCharCode]
    private let fanMax: [Double]
    private var acceleratorServices: [io_service_t] = []

    private static let plausibleTemp = 10.0...125.0
    private static let perfStatsKey = "PerformanceStatistics" as CFString

    init() {
        // Discover temperature sensors dynamically: key names differ per chip generation,
        // so filter by prefix and type.
        //   Tp* = CPU performance cores, Te* = CPU efficiency cores, Tg* = GPU.
        // Don't filter on the current value here: sensors on idle clusters read out of range
        // until the cluster wakes, so that would drop them for the life of the process.
        // `maxDouble` discards implausible values on every read.
        let keys = smc.allKeyCodes()
        var cpu: [FourCharCode] = []
        var gpu: [FourCharCode] = []
        let tByte = UInt8(ascii: "T")
        let pByte = UInt8(ascii: "p")
        let eByte = UInt8(ascii: "e")
        let gByte = UInt8(ascii: "g")

        for code in keys {
            if code.hasPrefix(tByte, pByte) || code.hasPrefix(tByte, eByte) {
                if smc.keyInfo(code)?.dataType == .smcFloat { cpu.append(code) }
            } else if code.hasPrefix(tByte, gByte) {
                if smc.keyInfo(code)?.dataType == .smcFloat { gpu.append(code) }
            }
        }
        cpuTempKeys = cpu
        gpuTempKeys = gpu

        let smc = self.smc
        let fanCount = smc.fanCount
        fanMax = (0..<fanCount).map { smc.fanMax($0) }
        fanActualKeys = (0..<fanCount).map { FourCharCode(smcKey: "F\($0)Ac") }
        refreshAcceleratorServices()
        fgLog("FanGuard: \(cpuTempKeys.count) CPU and \(gpuTempKeys.count) GPU temperature sensors, \(fanMax.count) fans")
    }

    deinit {
        releaseAcceleratorServices()
    }

    func sample(includeFans: Bool = true) -> Metrics {
        let fans: [FanReading] = includeFans
            ? fanMax.indices.map { FanReading(id: $0, rpm: smc.double(fanActualKeys[$0]) ?? 0, maxRPM: fanMax[$0]) }
            : []
        return Metrics(
            cpuUsage: cpuUsage(),
            gpuUsage: gpuUsage(),
            cpuTemp: smc.maxDouble(cpuTempKeys, in: Self.plausibleTemp),
            gpuTemp: smc.maxDouble(gpuTempKeys, in: Self.plausibleTemp),
            fans: fans
        )
    }

    // MARK: - CPU

    private func cpuUsage() -> Double? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let user = UInt64(info.cpu_ticks.0)    // CPU_STATE_USER
        let system = UInt64(info.cpu_ticks.1)  // CPU_STATE_SYSTEM
        let idle = UInt64(info.cpu_ticks.2)    // CPU_STATE_IDLE
        let nice = UInt64(info.cpu_ticks.3)    // CPU_STATE_NICE
        let busy = user + system + nice
        let total = busy + idle

        defer { previousTicks = (busy, total) }
        guard let prev = previousTicks, total > prev.total else { return nil }
        return Double(busy - prev.busy) / Double(total - prev.total) * 100
    }

    // MARK: - GPU

    private func refreshAcceleratorServices() {
        releaseAcceleratorServices()
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == kIOReturnSuccess else {
            return
        }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            acceleratorServices.append(service)
        }
    }

    private func releaseAcceleratorServices() {
        for service in acceleratorServices {
            IOObjectRelease(service)
        }
        acceleratorServices.removeAll(keepingCapacity: false)
    }

    private func gpuUsage() -> Double? {
        if acceleratorServices.isEmpty { refreshAcceleratorServices() }
        if let v = readGPUUsage(from: acceleratorServices) { return v }
        // Re-discover once in case an accelerator service was replaced.
        refreshAcceleratorServices()
        return readGPUUsage(from: acceleratorServices)
    }

    private func readGPUUsage(from services: [io_service_t]) -> Double? {
        var best: Double?
        for service in services {
            // Query only PerformanceStatistics instead of unserializing the entire property tree.
            guard let prop = IORegistryEntryCreateCFProperty(service, Self.perfStatsKey, kCFAllocatorDefault, 0),
                  let stats = prop.takeRetainedValue() as? [String: Any] else { continue }
            let value = (stats["Device Utilization %"] ?? stats["GPU Activity(%)"]) as? NSNumber
            if let v = value?.doubleValue {
                best = max(best ?? 0, v)
            }
        }
        return best
    }
}
