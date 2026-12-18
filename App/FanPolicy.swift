//
//  FanPolicy.swift
//  FanGuard
//
//  The threshold decision, free of timers, sensors and XPC so it can be driven with
//  synthetic readings. FanController owns one and acts on what it decides.
//

import Foundation

struct FanPolicy {
    struct Settings {
        var cpuEnabled = true
        var cpuThreshold = 85.0
        var gpuEnabled = true
        var gpuThreshold = 85.0
        var tempEnabled = true
        var tempThreshold = 90.0
        /// When on, CPU/GPU usage only counts while the hottest sensor is at least `usageMinTemp`.
        var usageGateEnabled = true
        var usageMinTemp = 70.0
        var engageDelay = 10.0
        var releaseDelay = 60.0
        /// Hysteresis margins: a metric counts as "calm" only below threshold − margin.
        var usageMargin = 15.0
        var tempMargin = 7.0
        /// How long a dip into the hysteresis band may keep the engage timer running.
        var dipGrace = 15.0
    }

    struct Decision {
        var wantMax: Bool
        var triggers: [String]
        var countdown: String?
    }

    private var overSince: Date?
    private var lastTrip: Date?
    private var calmSince: Date?

    func overDuration(now: Date) -> TimeInterval { overSince.map { now.timeIntervalSince($0) } ?? 0 }
    func calmDuration(now: Date) -> TimeInterval { calmSince.map { now.timeIntervalSince($0) } ?? 0 }

    /// Back off after a failed engage so the helper isn't retried every tick.
    mutating func restartEngageTimer(now: Date) {
        overSince = now
        lastTrip = now
    }

    mutating func resetCalm() { calmSince = nil }

    mutating func reset() {
        overSince = nil
        lastTrip = nil
        calmSince = nil
    }

    /// Threshold-mode decision. Call on every tick even in other modes, so timers stay current.
    mutating func evaluate(cpu: Double?, gpu: Double?, temp: Double?, settings s: Settings,
                           fansMaxed: Bool, now: Date) -> Decision {
        var trips: [String] = []
        var calm = true

        // Missing temperature data must not silently disable usage protection, so a nil
        // reading leaves the gate open. The gate closes `tempMargin` below where it opens,
        // so a fan that has just cooled the chip doesn't release and re-engage in a loop.
        let usageCanTrip = !s.usageGateEnabled || temp.map { $0 >= s.usageMinTemp } ?? true
        let usageCanHold = !s.usageGateEnabled || temp.map { $0 >= s.usageMinTemp - s.tempMargin } ?? true

        func checkUsage(_ enabled: Bool, _ value: Double?, _ threshold: Double, _ label: String) {
            guard enabled, let value else { return }
            if value >= threshold && usageCanTrip { trips.append("\(label) \(Int(value))% ≥ \(Int(threshold))%") }
            if value >= threshold - s.usageMargin && usageCanHold { calm = false }
        }
        checkUsage(s.cpuEnabled, cpu, s.cpuThreshold, "CPU")
        checkUsage(s.gpuEnabled, gpu, s.gpuThreshold, "GPU")
        if s.tempEnabled, let temp {
            if temp >= s.tempThreshold { trips.append("Temp \(Int(temp))°C ≥ \(Int(s.tempThreshold))°C") }
            if temp >= s.tempThreshold - s.tempMargin { calm = false }
        }

        if !trips.isEmpty {
            overSince = overSince ?? now
            lastTrip = now
            calmSince = nil
        } else if calm {
            calmSince = calmSince ?? now
            overSince = nil
            lastTrip = nil
        } else {
            // In the hysteresis band: hold current state. Brief dips (e.g. ML data-loading
            // stalls, GPU 95→75→95%) keep the engage timer running, but only for `dipGrace`.
            calmSince = nil
            if let lastTrip, now.timeIntervalSince(lastTrip) > s.dipGrace {
                overSince = nil
                self.lastTrip = nil
            }
        }

        if fansMaxed {
            let calmFor = calmDuration(now: now)
            let wantMax = calmSince == nil || calmFor < s.releaseDelay
            let countdown = calmSince != nil && wantMax ? "Releasing in \(Int(s.releaseDelay - calmFor))s" : nil
            return Decision(wantMax: wantMax, triggers: trips, countdown: countdown)
        }
        // A metric must still be over its threshold when the delay ends.
        let overFor = overDuration(now: now)
        let wantMax = !trips.isEmpty && overFor >= s.engageDelay
        let countdown = !trips.isEmpty && !wantMax ? "Maxing in \(Int(s.engageDelay - overFor))s" : nil
        return Decision(wantMax: wantMax, triggers: trips, countdown: countdown)
    }
}
