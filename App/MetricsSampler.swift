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
    private let cpuTempKeys: [String]
    private let gpuTempKeys: [String]
    private let fanMax: [Double]

    private static let plausibleTemp = 10.0...125.0

    init() {
        // Discover temperature sensors dynamically: key names differ per chip generation,
        // so filter by prefix and type.
        //   Tp* = CPU performance cores, Te* = CPU efficiency cores, Tg* = GPU.
        // Don't filter on the current value here: sensors on idle clusters read out of range
        // until the cluster wakes, so that would drop them for the life of the process.
        // `hottest` discards implausible values on every read.
        let keys = smc.allKeys()
        let smc = self.smc
        func live(_ prefixes: [String]) -> [String] {
            keys.filter { key in
                prefixes.contains(where: key.hasPrefix) && smc.read(key)?.dataType == "flt "
            }
        }
        cpuTempKeys = live(["Tp", "Te"])
        gpuTempKeys = live(["Tg"])
        fanMax = (0..<smc.fanCount).map { smc.fanMax($0) }
        fgLog("FanGuard: \(cpuTempKeys.count) CPU and \(gpuTempKeys.count) GPU temperature sensors, \(fanMax.count) fans")
    }

    func sample() -> Metrics {
        Metrics(
            cpuUsage: cpuUsage(),
            gpuUsage: gpuUsage(),
            cpuTemp: hottest(cpuTempKeys),
            gpuTemp: hottest(gpuTempKeys),
            fans: fanMax.indices.map { FanReading(id: $0, rpm: smc.fanActual($0), maxRPM: fanMax[$0]) }
        )
    }

    // MARK: - Temperature

    private func hottest(_ keys: [String]) -> Double? {
        keys.compactMap { smc.double($0) }
            .filter(Self.plausibleTemp.contains)
            .max()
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

    private func gpuUsage() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == kIOReturnSuccess else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var best: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            var props: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0) == kIOReturnSuccess,
                  let dict = props?.takeRetainedValue() as? [String: Any],
                  let stats = dict["PerformanceStatistics"] as? [String: Any] else { continue }
            let value = (stats["Device Utilization %"] ?? stats["GPU Activity(%)"]) as? NSNumber
            if let v = value?.doubleValue {
                best = max(best ?? 0, v)
            }
        }
        return best
    }
}
